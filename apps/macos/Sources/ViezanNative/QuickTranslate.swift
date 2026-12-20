import SwiftUI
import AppKit
import OSLog
import ViezanDomain

/// Quick translate: select text in any app, press the shortcut, and the translation replaces
/// it in place. A small indicator beside the pointer reports progress without taking focus
/// from that app. When the text cannot be replaced (read-only text, or an app that only
/// gives the selection through copy), the indicator becomes a card with the translation.
@MainActor final class QuickTranslate {
    enum Phase: Equatable {
        case reading
        case translating(String)                  // target language code
        case replaced
        case result(String, paste: Bool)          // translation, whether pasting is possible
        case noSelection, needsAccess, noText, needsScreenAccess
        case failed(String, String?)              // error code, provider detail
    }
    nonisolated static func noteDetail(source: String, target: String, text: (String) -> String) -> String {
        let targetName = text("lang_" + target)
        return source == "auto" ? targetName : text("lang_" + source) + " → " + targetName
    }

    @MainActor @Observable final class Model {
        var phase: Phase = .reading
        var sessionID: String?
        var language = ""
        var sourceLanguage = "auto"
        var source: String?  // nil for selection translation; empty until the screen region has been read
        func resultTitle(_ text: (String) -> String) -> String {
            text("quickResultTitle").replacingOccurrences(of: "{lang}", with: text("lang_" + language))
        }
        func screenAnnouncement(_ text: (String) -> String) -> String? {
            guard source != nil else { return nil }
            switch phase {
            case .noText: return text("quickNoText")
            case .needsScreenAccess: return text("quickNeedsScreenRecording")
            case .failed(let code, let detail): return [text("quickFailed"), text(code), detail].compactMap { $0 }.joined(separator: " ")
            case .result: return resultTitle(text)
            default: return nil
            }
        }
    }
    private let store: WorkbenchStore
    private let openMain: (String) -> Void
    private let model = Model()
    private var panel: NSPanel?
    private var replacementTarget: SelectedTextTarget?
    private var capturing = false
    private var run: Task<Void, Never>?
    private var hide: Task<Void, Never>?
    init(store: WorkbenchStore, openMain: @escaping (String) -> Void) { self.store = store; self.openMain = openMain }

    func start() {
        guard !capturing else { return }
        SelectionDiagnostics.record("quick-start")
        run?.cancel(); hide?.cancel()
        replacementTarget = nil; model.source = nil
        guard let application = NSWorkspace.shared.frontmostApplication, application.processIdentifier != ProcessInfo.processInfo.processIdentifier else {
            // Pressed while Viezan itself is in front: there is no other app's selection.
            show(.noSelection); return
        }
        store.desktopIntegration.refreshAccessibility()
        guard store.desktopIntegration.accessibilityGranted else { show(.needsAccess); return }
        show(.reading)
        run = Task { [weak self] in await self?.translate(from: application) }
    }

    func startScreen() {
        guard !capturing else { return }
        dismiss()
        model.source = ""; model.sessionID = nil
        guard CGPreflightScreenCaptureAccess() else { _ = CGRequestScreenCaptureAccess(); show(.needsScreenAccess); return }
        capturing = true
        run = Task {
            let capture = await Task.detached(priority: .userInitiated) { try Attachments.captureScreenText() }.result
            capturing = false
            guard !Task.isCancelled else { return }
            switch capture {
            case .failure(is CancellationError): return
            case .failure: show(.failed("captureError", nil))
            case .success(let text):
                model.source = text
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { show(.noText, hideAfter: 2.5); return }
                await translate(text: text, target: nil)
            }
        }
    }

    private func translate(from application: NSRunningApplication) async {
        guard !Task.isCancelled else { return }
        // Accessibility gives the exact range to replace; apps without it fall back to copy.
        let target = try? SelectedTextTarget.capture()
        SelectionDiagnostics.record("capture:\(target != nil);editable:\(target?.canReplace == true)")
        var text = target?.text
        if text == nil { text = await SelectionClipboard.copy(from: application) }
        guard !Task.isCancelled else { return }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { show(.noSelection, hideAfter: 5); return }
        await translate(text: text, target: target)
    }

    private func translate(text: String, target: SelectedTextTarget?) async {
        let detected = TextLanguage.detect(text)
        let language = store.quickTranslate.target(detected: detected)
        model.sourceLanguage = detected ?? "auto"
        let id = store.createDetachedSession(feature: .translate, draft: text)
        store.setPair(id, source: "auto", target: language)
        model.sessionID = id; model.language = language
        show(.translating(language))
        guard let task = store.submit(id) else { show(.failed(text.count > WorkbenchStore.translateLimit ? "sourceTooLong" : "providerError", nil)); return }
        while !Task.isCancelled, store.workspace.tasks.first(where: { $0.id == task.id })?.status == .running { try? await Task.sleep(for: .milliseconds(100)) }
        // Dismissed or restarted: the request stops with the card.
        if Task.isCancelled { store.cancel(task.id); return }
        guard let finished = store.workspace.tasks.first(where: { $0.id == task.id }) else { return }
        let output = store.session(id)?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard finished.status == .succeeded, !output.isEmpty else { show(.failed(finished.errorCode ?? "providerError", finished.errorDetail)); return }
        if model.source != nil { show(.result(output, paste: false)); return }
        SelectionDiagnostics.record("translation-ready;unchanged:\(output == text)")
        #if DEBUG
        Logger(subsystem: "app.viezan", category: "selection").notice("Translation ready; unchanged=\(output == text, privacy: .public); editable=\(target?.canReplace == true, privacy: .public)")
        #endif
        if let target, (try? await target.replace(with: output)) != nil {
            guard !Task.isCancelled else { return }
            show(.replaced, hideAfter: 1.5); return
        }
        guard !Task.isCancelled else { return }
        replacementTarget = target
        // Unknown/read-only targets keep the result available for manual copying.
        show(.result(output, paste: target?.canReplace == true))
    }

    private func show(_ phase: Phase, hideAfter seconds: Double? = nil) {
        let event: String
        switch phase {
        case .reading: event = "reading"
        case .translating: event = "translating"
        case .replaced: event = "replaced"
        case .result: event = "result-card"
        case .noSelection: event = "no-selection"
        case .needsAccess: event = "needs-access"
        case .noText: event = "no-text"
        case .needsScreenAccess: event = "needs-screen-access"
        case .failed: event = "provider-failed"
        }
        SelectionDiagnostics.record(event)
        model.phase = phase
        let window = panel ?? makePanel()
        panel = window
        // The view fixes its width per phase; measure its height and keep the top edge in place.
        let top = window.isVisible ? window.frame.maxY : nil
        let width = QuickTranslateView.width(phase)
        // The live view has not re-rendered for the new phase yet; measure a fresh one.
        let measure = NSHostingController(rootView: QuickTranslateView(store: store, model: model, actions: .init(close: {}, open: {}, settings: {}, screen: {}, paste: { _ in })))
        let fitting = measure.sizeThatFits(in: NSSize(width: width, height: metric("reading")))
        window.setContentSize(NSSize(width: width, height: ceil(fitting.height)))
        if let top { window.setFrameTopLeftPoint(NSPoint(x: window.frame.minX, y: top)); keepOnScreen(window) } else { place(window) }
        // The SwiftUI material is rounded, but its AppKit backing view is rectangular.
        // Clip that backing layer too, then recompute the native shadow after resizing.
        if let content = window.contentView {
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.clear.cgColor
            content.layer?.cornerRadius = metric("surfaceRadius")
            content.layer?.cornerCurve = .continuous
            content.layer?.masksToBounds = true
            content.layoutSubtreeIfNeeded()
        }
        window.invalidateShadow()
        window.orderFrontRegardless()
        if let message = model.screenAnnouncement(store.text) {
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        }
        hide?.cancel()
        if let seconds { hide = Task { [weak self] in try? await Task.sleep(for: .seconds(seconds)); guard !Task.isCancelled else { return }; self?.dismiss() } }
    }
    func dismiss() { run?.cancel(); hide?.cancel(); replacementTarget = nil; panel?.orderOut(nil) }

    private func makePanel() -> NSPanel {
        // Non-activating so the selection's app keeps focus and its text can be replaced.
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.level = .floating; window.hidesOnDeactivate = false
        window.isOpaque = false; window.backgroundColor = .clear; window.hasShadow = true; window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let host = QuickTranslateHostingView(rootView: QuickTranslateView(store: store, model: model, actions: .init(
            close: { [weak self] in self?.dismiss() },
            open: { [weak self] in guard let self, let id = self.model.sessionID else { return }; self.dismiss(); self.openMain(id) },
            settings: { [weak self] in
                guard let self else { return }
                if self.model.phase == .needsScreenAccess { openScreenRecordingSettings() } else { self.store.desktopIntegration.requestAccessibility() }
                self.dismiss()
            },
            screen: { [weak self] in self?.startScreen() },
            paste: { [weak self] text in
                guard let self, let target = self.replacementTarget else { return }
                self.run?.cancel()
                self.run = Task {
                    let replaced = (try? await target.replace(with: text)) != nil
                    guard !Task.isCancelled else { return }
                    if replaced { self.show(.replaced, hideAfter: 1.5) }
                    else { self.show(.result(text, paste: false)) }
                }
            })))
        host.sizingOptions = []; window.contentView = host
        return window
    }
    /// Below and to the right of the pointer, flipped above or left when the screen ends.
    private func place(_ window: NSWindow) {
        let pointer = NSEvent.mouseLocation, offset = metric("inset")
        window.setFrameTopLeftPoint(NSPoint(x: pointer.x + offset, y: pointer.y - offset))
        keepOnScreen(window, pointer: pointer)
    }
    private func keepOnScreen(_ window: NSWindow, pointer: NSPoint? = nil) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer ?? window.frame.origin) }) ?? window.screen ?? NSScreen.main else { return }
        let bounds = screen.visibleFrame, gap = metric("inset")
        var frame = window.frame
        if frame.maxX > bounds.maxX { frame.origin.x = (pointer.map { $0.x - gap - frame.width } ?? bounds.maxX - frame.width) }
        if frame.minY < bounds.minY { frame.origin.y = (pointer.map { $0.y + gap } ?? bounds.minY) }
        frame.origin.x = min(max(frame.origin.x, bounds.minX), bounds.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, bounds.minY), bounds.maxY - frame.height)
        window.setFrame(frame, display: true)
    }
}

func openScreenRecordingSettings() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
}

/// A transparent native backing view keeps the window's rectangular bounds invisible.
private final class QuickTranslateHostingView<Content: View>: NSHostingView<Content> {
    override var isOpaque: Bool { false }
}

struct QuickTranslateView: View {
    struct Actions { var close: () -> Void; var open: () -> Void; var settings: () -> Void; var screen: () -> Void; var paste: (String) -> Void }
    let store: WorkbenchStore
    let model: QuickTranslate.Model
    let actions: Actions
    @Environment(\.colorScheme) private var scheme
    static func width(_ phase: QuickTranslate.Phase) -> CGFloat {
        switch phase { case .result, .failed, .needsAccess, .needsScreenAccess: metric("reading") * metric("quickCard"); default: metric("sidebar") + metric("rail") }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: metric("gap")) {
            switch model.phase {
            case .reading: status(store.text("quickReading"), busy: true)
            case .translating(let target): status(store.text("quickTranslating").replacingOccurrences(of: "{lang}", with: store.text("lang_" + target)), busy: true)
            case .replaced: status(store.text("quickReplaced"), symbol: "checkmark.circle.fill", tone: contentColor("success", scheme))
            case .noSelection:
                status(store.text("quickNoSelection"), symbol: "exclamationmark.circle", tone: contentColor("warning", scheme))
                // The same Quick Translate, the other way to give it text.
                HStack { Spacer(); Button(store.text("translateScreen"), action: actions.screen).buttonStyle(.vznOutline).fixedSize() }
            case .noText: status(store.text("quickNoText"), symbol: "exclamationmark.circle", tone: contentColor("warning", scheme))
            case .needsAccess, .needsScreenAccess:
                header(store.text(model.phase == .needsScreenAccess ? "quickNeedsScreenRecording" : "quickNeedsAccessibility"), symbol: "lock.shield", tone: contentColor("warning", scheme))
                HStack { Spacer(); Button(store.text("openSystemSettings"), action: actions.settings).buttonStyle(.vznPrimary) }
            case .failed(let code, let detail):
                header(store.text("quickFailed"), symbol: "exclamationmark.triangle", tone: contentColor("danger", scheme))
                Text(store.text(code)).font(.vzn("smallScale")).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.vzn("captionScale")).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled) }
                if model.sessionID != nil { HStack { Spacer(); Button(store.text("openInTranslate"), action: actions.open).buttonStyle(.vznOutline) } }
            case .result(let text, let paste):
                Text(model.resultTitle(store.text)).font(.system(size: NSFont.systemFontSize, weight: .semibold))
                    .foregroundStyle(contentColor("text-strong", scheme)).padding(.trailing, metric("gutter")).accessibilityAddTraits(.isHeader)
                if let source = model.source {
                    Text(source).font(.vzn("smallScale")).foregroundStyle(contentColor("text-muted", scheme)).lineLimit(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).help(source).accessibilityLabel(store.text("source")).accessibilityValue(source)
                }
                Text(text).font(readingFont(store)).foregroundStyle(contentColor("text-strong", scheme)).textSelection(.enabled).lineLimit(12).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading).help(text)
                    .accessibilityLabel(store.text("result"), isEnabled: model.source != nil).accessibilityValue(text, isEnabled: model.source != nil)
                if let id = model.sessionID, let session = store.session(id) {
                    let seconds = store.workspace.tasks.first(where: { $0.request.sessionID == id })?.duration
                    Text(ModelLineup.shortName(session.model) + (seconds.map { " · " + durationText($0, store: store) } ?? "")).font(.vzn("smallScale")).foregroundStyle(contentColor("text-muted", scheme)).lineLimit(1).help(session.model)
                }
                if !paste, model.source == nil { Text(store.text("quickReadOnly")).font(.vzn("smallScale")).foregroundStyle(contentColor("text-muted", scheme)) }
                HStack(spacing: metric("small")) {
                    let pin = PinAsNoteButton(label: store.text("pinAsNote"), text: text, origin: .translate,
                                              detail: QuickTranslate.noteDetail(source: model.sourceLanguage, target: model.language, text: store.text),
                                              onCreate: actions.close)
                    Button(store.text("openInTranslate"), action: actions.open).buttonStyle(.vznQuiet).fixedSize()
                    Spacer(minLength: 0)
                    pin
                    Button(store.text("copy")) { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string); actions.close() }
                        .buttonStyle(paste ? .vznOutline : .vznPrimary).fixedSize()
                    if paste { Button(store.text("quickPaste")) { actions.paste(text) }.buttonStyle(.vznPrimary).fixedSize() }
                }
            }
        }
        .padding(metric("inset"))
        .frame(width: Self.width(model.phase), alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        // Glass: the floating `.float` card.
        .background { ReadingPanelSurface() }
        .overlay(alignment: .topTrailing) {
            Button(action: actions.close) { Image(systemName: "xmark").font(.vzn("captionScale")) }
                .buttonStyle(.vznQuiet).foregroundStyle(.secondary).padding(metric("small"))
                .help(store.text("close")).accessibilityLabel(store.text("close"))
        }
        .accessibilityElement(children: .contain)
    }
    private func status(_ text: String, busy: Bool = false, symbol: String = "", tone: Color = .accentColor) -> some View {
        HStack(spacing: metric("small")) {
            if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol).foregroundStyle(tone) }
            Text(text).font(.vzn("labelScale")).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }.padding(.trailing, metric("gutter")).accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
    }
    private func header(_ text: String, symbol: String, tone: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: metric("small")) {
            Image(systemName: symbol).foregroundStyle(tone)
            Text(text).font(.vzn("labelScale", .semibold)).fixedSize(horizontal: false, vertical: true)
        }.padding(.trailing, metric("gutter"))
    }
}
