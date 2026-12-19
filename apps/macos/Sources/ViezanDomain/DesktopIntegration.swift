import AppKit
@preconcurrency import ApplicationServices
import Carbon
import NaturalLanguage
import Observation

public struct NativeShortcut: Codable, Identifiable, Sendable {
    public var id: String
    public var key: String
    public var enabled: Bool
}
@MainActor @Observable public final class DesktopIntegration {
    nonisolated public static let defaults = ["quickChat": "Control+Option+Space", "translateSelection": "Option+T", "launcher": "Option+Space", "translateScreen": "Option+Shift+T"]
    nonisolated private static let defaultShortcuts: [NativeShortcut] = [
        .init(id: "quickChat", key: defaults["quickChat"]!, enabled: false),
        .init(id: "translateSelection", key: defaults["translateSelection"]!, enabled: false),
        .init(id: "launcher", key: defaults["launcher"]!, enabled: false),
        .init(id: "translateScreen", key: defaults["translateScreen"]!, enabled: false)]
    public private(set) var shortcuts = defaultShortcuts
    /// Virtual key code → the name the stored "Modifier+Key" string uses ("T", "Space").
    nonisolated public static func keyName(code: UInt16) -> String? {
        keyCodes.first { $0.value == UInt32(code) }.map { $0.key == "space" ? "Space" : $0.key.uppercased() }
    }
    /// A stored string the hot-key registry accepts: a listed key plus ⌘, ⌃ or ⌥.
    nonisolated public static func isValid(_ key: String) -> Bool { parse(key) != nil }
    nonisolated private static let keyCodes: [String: UInt32] = ["a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,"1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"9":25,"7":26,"8":28,"0":29,"o":31,"u":32,"i":34,"p":35,"l":37,"j":38,"k":40,"n":45,"m":46,"space":49]
    public private(set) var error: String?
    public var onAction: ((String) -> Void)?
    /// Read again when the app becomes active, since the user grants it in System Settings.
    public private(set) var accessibilityGranted = AXIsProcessTrusted()
    public func refreshAccessibility() { let value = AXIsProcessTrusted(); if value != accessibilityGranted { accessibilityGranted = value } }
    @ObservationIgnored private var references: [String: EventHotKeyRef] = [:]
    @ObservationIgnored private var handler: EventHandlerRef?
    @ObservationIgnored private let file = FilePersistence.previewURL().deletingLastPathComponent().appendingPathComponent("shortcuts.json")
    public init() {
        if let data = try? Data(contentsOf: file), let values = try? JSONDecoder().decode([NativeShortcut].self, from: data), let restored = Self.merged(values) { shortcuts = restored }
    }
    nonisolated static func merged(_ stored: [NativeShortcut]) -> [NativeShortcut]? {
        guard !stored.isEmpty else { return nil }
        var result = defaultShortcuts
        var seen = Set<String>()
        for shortcut in stored {
            guard seen.insert(shortcut.id).inserted, let index = result.firstIndex(where: { $0.id == shortcut.id }) else { return nil }
            if parse(shortcut.key) != nil { result[index] = shortcut }
        }
        return result
    }
    public func activate() {
        guard handler == nil else { return }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var identifier = EventHotKeyID()
            guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, .init(MemoryLayout<EventHotKeyID>.size), nil, &identifier) == noErr else { return OSStatus(eventNotHandledErr) }
            let integration = Unmanaged<DesktopIntegration>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { integration.trigger(Int(identifier.id)) }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard result == noErr else { error = "shortcutError"; return }
        for shortcut in shortcuts where shortcut.enabled { if !register(shortcut) { error = "shortcutError" } }
    }
    public func requestAccessibility() {
        // The prompt lists Viezan in Privacy & Security › Accessibility and offers to open it.
        accessibilityGranted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }
    public func configure(_ id: String, key: String, enabled: Bool) {
        guard let index = shortcuts.firstIndex(where: { $0.id == id }) else { return }
        let value = NativeShortcut(id: id, key: key, enabled: enabled)
        guard Self.parse(key) != nil else { error = "shortcutError"; return }
        let previous = shortcuts[index]
        if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
        if enabled && !register(value) { if previous.enabled { _ = register(previous) }; error = "shortcutError"; return }
        var next = shortcuts; next[index] = value
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            shortcuts = next; error = nil
        } catch {
            if let reference = references.removeValue(forKey: id) { UnregisterEventHotKey(reference) }
            if previous.enabled { _ = register(previous) }; self.error = "shortcutError"
        }
    }
    public func shutdown() {
        for reference in references.values { UnregisterEventHotKey(reference) }; references.removeAll()
        if let handler { RemoveEventHandler(handler) }; handler = nil
    }
    private func trigger(_ index: Int) { SelectionDiagnostics.record("hotkey-received"); guard shortcuts.indices.contains(index), shortcuts[index].enabled else { return }; onAction?(shortcuts[index].id) }
    private func register(_ shortcut: NativeShortcut) -> Bool {
        guard let (key, modifiers) = Self.parse(shortcut.key), let index = shortcuts.firstIndex(where: { $0.id == shortcut.id }) else { return false }
        var reference: EventHotKeyRef?
        guard RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 0x565A4E31, id: UInt32(index)), GetApplicationEventTarget(), 0, &reference) == noErr, let reference else { return false }
        references[shortcut.id] = reference; SelectionDiagnostics.record("hotkey-registered:" + shortcut.id); return true
    }
    nonisolated private static func parse(_ input: String) -> (UInt32, UInt32)? {
        let keys = keyCodes
        let parts = input.lowercased().split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last.flatMap({ keys[$0] }), parts.count > 1 else { return nil }
        var flags: UInt32 = 0
        for part in parts.dropLast() {
            switch part { case "command", "cmd", "meta": flags |= UInt32(cmdKey); case "control", "ctrl": flags |= UInt32(controlKey); case "option", "alt": flags |= UInt32(optionKey); case "shift": flags |= UInt32(shiftKey); default: return nil }
        }
        guard flags & UInt32(cmdKey | controlKey | optionKey) != 0 else { return nil }; return (key, flags)
    }
}
/// The language of a selection, among the languages Viezan translates; nil when unsure.
public enum TextLanguage {
    public static func detect(_ text: String) -> String? {
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = NativeResources.shared.nativeLanguages.map { NLLanguage(rawValue: $0 == "zh" ? "zh-Hans" : $0 == "zh-TW" ? "zh-Hant" : $0) }
        recognizer.processString(String(text.prefix(2000)))
        guard let (language, confidence) = recognizer.languageHypotheses(withMaximum: 1).first, confidence >= 0.5 else { return nil }
        switch language.rawValue { case "zh-Hans": return "zh"; case "zh-Hant": return "zh-TW"; case let code: return code }
    }
}
/// For apps whose text does not expose the selection to Accessibility (browsers, Electron):
/// copy it with ⌘C and put the pasteboard back. Needs Accessibility to post the keystroke.
@MainActor public enum SelectionClipboard {
    public static func copy(from application: NSRunningApplication) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let board = NSPasteboard.general, saved = snapshot(board), before = board.changeCount
        post(key: 8, to: application)  // C
        for _ in 0..<12 where board.changeCount == before { try? await Task.sleep(for: .milliseconds(50)) }
        // Nothing was copied: the pasteboard is still the person's own and stays untouched.
        guard board.changeCount != before else { return nil }
        let text = board.string(forType: .string)
        restore(saved, to: board)
        guard let text, !text.isEmpty, text.utf8.count <= 131072 else { return nil }
        return text
    }
    /// Only called with a captured target whose value and selection still match.
    static func paste(_ text: String, into application: NSRunningApplication,
                      isCurrent: () -> Bool, verify: () async -> Bool) async -> Bool {
        guard AXIsProcessTrusted(), !Task.isCancelled, !application.isTerminated,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == application.processIdentifier,
              isCurrent(), !text.isEmpty else { return false }
        let board = NSPasteboard.general, saved = snapshot(board)
        board.clearContents(); board.setString(text, forType: .string)
        let ownedChange = board.changeCount
        defer { if board.changeCount == ownedChange { restore(saved, to: board) } }
        guard isCurrent(), !Task.isCancelled else { return false }
        post(key: 9, to: application)
        return await verify()
    }
    private static func post(key: CGKeyCode, to application: NSRunningApplication) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { continue }
            event.flags = .maskCommand; event.postToPid(application.processIdentifier)
        }
    }
    private static func snapshot(_ board: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        (board.pasteboardItems ?? []).map { item in Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }) }
    }
    private static func restore(_ items: [[NSPasteboard.PasteboardType: Data]], to board: NSPasteboard) {
        board.clearContents()
        board.writeObjects(items.map { values in let item = NSPasteboardItem(); for (type, data) in values { item.setData(data, forType: type) }; return item })
    }
}
public struct LauncherApplication: Identifiable, Sendable { public let id: String; public let name: String }
public enum LauncherCatalog {
    public static func applications() -> [LauncherApplication] { (try? catalog()) ?? [] }
    public static func catalog(roots requestedRoots: [URL]? = nil) throws -> [LauncherApplication] {
        let fm = FileManager.default
        let roots = requestedRoots ?? [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"), fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var result: [LauncherApplication] = []
        var readableRoot = false
        for root in roots {
            guard (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            var failed = false
            guard let iterator = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                               options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, _ in
                if url.standardizedFileURL.path == root.standardizedFileURL.path { failed = true }
                return true
            }) else { continue }
            for case let url as URL in iterator {
                if iterator.level > 3 { iterator.skipDescendants(); continue }
                if url.pathExtension == "app" { result.append(.init(id: url.path, name: Bundle(url: url)?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? url.deletingPathExtension().lastPathComponent)); iterator.skipDescendants() }
            }
            if !failed { readableRoot = true }
        }
        guard readableRoot else { throw CocoaError(.fileReadUnknown) }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
