import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import ViezanDomain

@MainActor final class MemoryPersistence: WorkspacePersistence {
    var value: Workspace?
    var failLoad = false
    var failSave = false
    var failAfterWrites: Int?
    var writes = 0
    func load() throws -> Workspace? { if failLoad { throw StorageFailure.invalidData }; return value }
    func save(_ workspace: Workspace) throws { if failSave || writes == failAfterWrites { throw StorageFailure.invalidData }; value = workspace; writes += 1 }
}

@Test func workspaceDropsRetiredBrowserSettingsDuringRecovery() throws {
    let original = Workspace()
    var snapshot = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
    snapshot["bridge"] = ["automatic": true, "origins": ["https://example.org"]] as [String: Any]
    snapshot["disabledModules"] = ["bridge", "thermal"]
    let data = try JSONSerialization.data(withJSONObject: snapshot)
    let restored = try JSONDecoder().decode(Workspace.self, from: data).upgrading().validated()
    #expect(restored.disabledModules == ["thermal"])
    #expect(restored.active == original.active)
    let saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(restored)) as? [String: Any])
    #expect(saved["bridge"] == nil)
}

@Test @MainActor func sessionsKeepIndependentDraftsAndModelsWhileTasksRun() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let chat = store.session.id
    store.setDraft(chat, "Chat prompt"); store.setModel(chat, "demo.slow")
    let first = try #require(store.submit(chat))
    store.setDraft(chat, "Next message")
    store.navigate(.translate)
    let translate = store.session.id
    let translationModel = store.workspace.modelForNextRequest(store.session)
    store.setDraft(translate, "Translate prompt")
    let second = try #require(store.submit(translate))
    store.setModel(chat, "demo.standard")
    store.receive(taskID: first.id, attemptID: first.attemptID, chunk: "Reply")
    #expect(store.session.id == translate)
    #expect(store.session.model == translationModel)
    #expect(store.session.output.isEmpty)
    #expect(first.request.model == "demo.slow")
    store.cancel(first.id)
    #expect(store.running(translate)?.id == second.id)
    store.select(chat)
    #expect(store.session.draft == "Next message")
    #expect(store.session.messages.last?.text == "Reply")
}

@Test @MainActor func defaultModelFollowsNewWorkAcrossFeaturesAndSurvivesReload() throws {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    let chat = store.session.id
    let firstModel = "ollama:fixture", nextModel = "gemini:fixture"
    store.setModel(chat, firstModel)
    store.setDraft(chat, "First question")
    let first = try #require(store.submit(chat))
    store.navigate(.translate)
    let translation = store.session.id
    store.setDraft(translation, "Hello")
    let running = try #require(store.submit(translation))
    #expect(running.request.model == firstModel)
    store.navigate(.dictionary)
    store.setModel(store.session.id, nextModel)
    #expect(store.running(chat)?.request == first.request)
    #expect(store.running(translation)?.request == running.request)
    store.cancel(running.id)
    store.retry(running.id)
    #expect(store.running(translation)?.request == running.request)
    store.cancel(running.id)
    #expect(store.submit(translation)?.request.model == nextModel)
    store.cancel(first.id)
    store.select(chat)
    #expect(store.workspace.modelForNextRequest(store.session) == firstModel)
    store.newSession()
    #expect(store.session.model == nextModel)
    let restored = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(restored.workspace.defaultModel == nextModel)
    let quickChat = restored.createDetachedSession(feature: .chat)
    #expect(restored.session(quickChat)?.model == nextModel)
    // Interpretation has its own transcript and updates only the shared preference.
    restored.setModel(nil, firstModel)
    let quickTranslate = restored.createDetachedSession(feature: .translate, draft: "Hi")
    #expect(restored.submit(quickTranslate)?.request.model == firstModel)
    #expect(restored.workspace.tasks.first { $0.id == first.id }?.request.model == firstModel)
    #expect(restored.session(chat)?.model == firstModel)
    restored.setModel(nil, "invalid")
    #expect(restored.workspace.defaultModel == firstModel)
}

@Test @MainActor func cancellationAndRetryRejectOldAttemptWithoutDuplicatingMessages() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.setDraft(store.session.id, "Question")
    let task = try #require(store.submit(store.session.id))
    store.cancel(task.id)
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "late")
    #expect(store.session.messages.last?.text == "")
    store.retry(task.id)
    let attempt = try #require(store.running(store.session.id))
    #expect(attempt.attemptID != task.attemptID)
    #expect(attempt.attemptNumber == 2)
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "old attempt", terminal: .succeeded)
    store.receive(taskID: attempt.id, attemptID: attempt.attemptID, chunk: "New reply", terminal: .succeeded)
    #expect(store.session.messages.count == 2)
    #expect(store.session.messages.last?.text == "New reply")
    #expect(store.workspace.tasks.count == 1)
}

@Test @MainActor func editingTranslationInvalidatesOutputAndStaleCompletion() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.translate)
    let id = store.session.id
    store.setDraft(id, "Original")
    let task = try #require(store.submit(id))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Old result")
    store.setDraft(id, "Edited")
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "late", terminal: .succeeded)
    #expect(store.session.draft == "Edited")
    #expect(store.session.output.isEmpty)
    #expect(!store.canRetry(store.workspace.tasks[0]))
    let next = try #require(store.submit(id))
    store.setPair(id, source: "en", target: "ja")
    store.receive(taskID: next.id, attemptID: next.attemptID, chunk: "wrong language", terminal: .succeeded)
    #expect(store.session.output.isEmpty)
    #expect(store.session.target == "ja")
}

@Test @MainActor func recoveryKeepsPartialResultAndNeverRestartsTasks() throws {
    let persistence = MemoryPersistence()
    let first = WorkbenchStore(persistence: persistence, automaticProvider: false)
    first.setDraft(first.session.id, "Question")
    let task = try #require(first.submit(first.session.id))
    first.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Partial")
    first.setDraft(first.session.id, "Unsent draft"); first.save() // typing is flushed after a short pause
    let recovered = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(recovered.recovered)
    #expect(recovered.workspace.tasks[0].status == .interrupted)
    #expect(recovered.session.messages.last?.text == "Partial")
    #expect(recovered.session.draft == "Unsent draft")
    #expect(recovered.running(recovered.session.id) == nil)
}

@Test @MainActor func storageFailureIsVisibleAndRetryDoesNotDiscardDraft() {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    persistence.failSave = true
    store.setDraft(store.session.id, "Keep me"); store.save() // typing is flushed after a short pause
    #expect(store.storageError == "storageError")
    #expect(store.session.draft == "Keep me")
    persistence.failSave = false; store.save()
    #expect(store.storageError == nil)
    #expect(persistence.value?.sessions.first?.draft == "Keep me")
}

@Test @MainActor func malformedStorageIsNotOverwritten() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("workbench.json")
    let original = Data("invalid-json".utf8)
    try original.write(to: url)
    let store = WorkbenchStore(persistence: FilePersistence(url: url), automaticProvider: false)
    store.setDraft(store.session.id, "New in-memory draft"); store.save()
    #expect(store.loadBlocked)
    #expect(try Data(contentsOf: url) == original)
}

@Test @MainActor func fileRoundTripAndSchemaValidation() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let storage = FilePersistence(url: directory.appendingPathComponent("workbench.json"))
    var workspace = Workspace()
    workspace.sessions[0].draft = "日本語・Tiếng Việt"
    try storage.save(workspace)
    #expect(try storage.load() == workspace)
    workspace.schemaVersion = 99
    #expect(throws: (any Error).self) { try storage.save(workspace) }
    #expect(try storage.load()?.schemaVersion == 1)
}

@Test func resourcesHaveLocaleParityAndCanonicalMetrics() {
    let resource = NativeResources.shared
    #expect(Set(resource.locales["vi"]!.keys) == Set(resource.locales["en"]!.keys))
    #expect(Set(resource.locales["vi"]!.keys) == Set(resource.locales["ja"]!.keys))
    #expect(resource.fixtures.models.count == 3)
    #expect(resource.metric("reading") > resource.metric("sidebar"))
    #expect(resource.textScales["small"]! < resource.textScales["medium"]!)
    #expect(resource.textScales["large"]! > resource.textScales["medium"]!)
}

@Test @MainActor func appearancePersistsWithoutChangingSessionsOrRunningRequests() throws {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    store.setDraft(store.session.id, "Question")
    let task = try #require(store.submit(store.session.id))
    store.setDraft(store.session.id, "Unsent next message")
    let before = store.workspace
    store.setAppearance(mode: .light, textSize: .large)
    store.setLocale("ja")
    #expect(store.workspace.sessions == before.sessions)
    #expect(store.workspace.tasks == before.tasks)
    #expect(store.workspace.active == before.active)
    #expect(store.workspace.tasks.first?.request.locale == task.request.locale)
    let restored = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(restored.workspace.preferences.mode == .light)
    #expect(restored.workspace.preferences.textSize == .large)
    #expect(restored.session.draft == "Unsent next message")
    #expect(restored.workspace.locale == "ja")
    #expect(restored.workspace.tasks.first?.status == .interrupted)
    persistence.failSave = true
    store.setAppearance(mode: .dark)
    #expect(store.storageError == "storageError")
    #expect(store.session.draft == "Unsent next message")
    persistence.failSave = false; store.save()
    #expect(persistence.value?.preferences.mode == .dark)
}

@Test func oldSnapshotsDefaultAppearanceAndInvalidValuesFailClosed() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contracts/native-workbench/recovery-fixture.json")
    let original = try Data(contentsOf: url)
    let old = try JSONDecoder().decode(Workspace.self, from: original).upgrading().validated()
    #expect(old.appearance?.preset == "glass")
    #expect(old.preferences.mode == .system)
    #expect(old.preferences.textSize == .medium)
    var object = try #require(JSONSerialization.jsonObject(with: original) as? [String: Any])
    object["appearance"] = ["mode": "invalid", "textSize": "large"]
    let invalid = try JSONSerialization.data(withJSONObject: object)
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Workspace.self, from: invalid) }
}

@Test @MainActor func savedAppearanceMigratesToGlass() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let storage = FilePersistence(url: url)
    var snapshot = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(Workspace())) as? [String: Any])
    for preset in [nil, NSNull(), "glass", "graphite", "paper", "corporate", "midnight", "unknown"] as [Any?] {
        for mode in AppearanceMode.allCases {
            var appearance: [String: Any] = ["mode": mode.rawValue, "textSize": "large", "accent": "teal"]
            appearance["preset"] = preset
            snapshot["appearance"] = appearance
            let original = try JSONSerialization.data(withJSONObject: snapshot)
            try original.write(to: url)
            let store = WorkbenchStore(persistence: storage, automaticProvider: false)
            if preset as? String == "unknown" {
                #expect(store.loadBlocked)
                store.save()
                #expect(try Data(contentsOf: url) == original)
                continue
            }
            let source = try JSONDecoder().decode(Workspace.self, from: original)
            let preview = try NativeBackup.preview(NativeBackup.export(source))
            #expect(preview.migratedAppearance == ["graphite", "paper", "corporate", "midnight"].contains(preset as? String ?? ""))
            #expect(!store.loadBlocked && store.storageError == nil)
            #expect(store.workspace.preferences.preset == "glass")
            #expect(store.workspace.preferences.mode == (preset as? String == "midnight" ? .dark : mode))
            #expect(store.workspace.preferences.textSize == .large)
            #expect(store.workspace.preferences.accent == "teal")
            store.save()
            let saved = try JSONDecoder().decode(Workspace.self, from: Data(contentsOf: url))
            #expect(saved.schemaVersion == 1 && saved.preferences == store.workspace.preferences)
        }
    }
}

@Test func settingsSearchIncludesLocalizedRowLabelsWithoutDiacritics() {
    let resource = NativeResources.shared
    #expect(Set(resource.settings(query: "  ", locale: "vi").map(\.id)) == Set(resource.settingsSections.map(\.id)))
    #expect(resource.settings(query: "co chu", locale: "vi").map(\.id) == ["appearance"])
    #expect(resource.settings(query: "ngon ngu", locale: "vi").map(\.id) == ["general"])
    #expect(resource.settings(query: "text size", locale: "en").map(\.id) == ["appearance"])
    #expect(resource.settings(query: "文字サイズ", locale: "ja").map(\.id) == ["appearance"])
    #expect(resource.settings(query: "missing-setting", locale: "ja").isEmpty)
}

@Test @MainActor func historyIncludesEmptyQueryAndAccentInsensitiveContent() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let id = store.session.id
    store.setDraft(id, "Đổi ngôn ngữ 日本語")
    let task = try #require(store.submit(id))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Phản hồi tiếng Việt", terminal: .succeeded)
    #expect(store.history(query: "").count == 1)
    #expect(store.history(query: "  ").count == 1)
    #expect(store.history(query: "doi ngon ngu").first?.id == id)
    #expect(store.history(query: "phan hoi").first?.id == id)
    #expect(store.history(query: "日本語").first?.id == id)
    store.navigate(.translate)
    #expect(store.history(query: "doi ngon ngu").isEmpty)
}

@Test @MainActor func sharedRecoveryContractPreservesUnicodeAndIdentities() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../contracts/native-workbench/recovery-fixture.json")
    let persistence = MemoryPersistence()
    persistence.value = try JSONDecoder().decode(Workspace.self, from: Data(contentsOf: url)).upgrading().validated()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(store.workspace.tasks[0].status == .interrupted)
    #expect(store.workspace.tasks[0].attemptID == "attempt-fixture")
    #expect(store.workspace.tasks[0].request.model == "ollama:llama3.2")
    #expect(store.session.draft == "Bản nháp chưa gửi")
    #expect(store.session.messages.last?.text == "Phản hồi dở dang")
}

@Test @MainActor func streamingWritesAreCoalescedAndQuitFlushesPartialOutput() throws {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    store.setDraft(store.session.id, "Question")
    let task = try #require(store.submit(store.session.id))
    let before = persistence.writes
    for _ in 0..<100 { store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "a") }
    #expect(persistence.writes == before)
    store.shutdown()
    #expect(persistence.writes == before + 1)
    #expect(persistence.value?.tasks.first?.status == .interrupted)
    #expect(persistence.value?.sessions.first?.messages.last?.text.count == 100)
}

@Test @MainActor func navigationPreferencePreservesWorkAndSurvivesRecovery() throws {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(!store.workspace.navigationCollapsed)
    store.setDraft(store.session.id, "Keep draft")
    let before = store.workspace
    store.setNavigationCollapsed(true)
    #expect(store.workspace.sessions == before.sessions)
    #expect(store.workspace.tasks == before.tasks)
    store.navigate(.translate)
    #expect(store.workspace.navigationCollapsed)
    let restored = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(restored.workspace.navigationCollapsed)
    persistence.failSave = true
    store.setNavigationCollapsed(false)
    #expect(store.storageError == "storageError")
    #expect(!store.workspace.navigationCollapsed)
    persistence.failSave = false; store.save()
    #expect(persistence.value?.navigationCollapsed == false)
    let writes = persistence.writes
    store.setNavigationCollapsed(false)
    #expect(persistence.writes == writes)
}

@Test func navigationPreferenceRejectsInvalidTypeAndSupportsOlderSnapshot() throws {
    let data = try JSONEncoder().encode(Workspace())
    #expect(try JSONDecoder().decode(Workspace.self, from: data).navigationCollapsed == false)
    var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    json["shell"] = ["navigationCollapsed": "false"]
    let invalid = try JSONSerialization.data(withJSONObject: json)
    #expect(throws: (any Error).self) { try JSONDecoder().decode(Workspace.self, from: invalid) }
}

@Test func commandsMatchVietnameseWithoutAccentsAndJapanese() {
    let resources = NativeResources.shared
    #expect(resources.matchingCommands(query: "lich su", locale: "vi").contains { $0.id == "history" })
    #expect(resources.matchingCommands(query: resources.text("history", locale: "ja"), locale: "ja").contains { $0.id == "history" })
}

@Test func commandPaletteListsDestinationsInNavigationOrderBeforeActions() {
    let resources = NativeResources.shared
    let ids = resources.matchingCommands(query: "", locale: "vi").map(\.id)
    let destinations = resources.navigation.map(\.id)
    #expect(Array(ids.prefix(destinations.count)) == destinations)
}

// Provider notices must not warn before the first probe; afterwards the flag holds
// whether or not a local runtime answered.
@Test @MainActor func localRuntimeReportsCheckedOnlyAfterAProbe() async {
    let runtime = LocalRuntime()
    #expect(!runtime.checked)
    await runtime.refresh()
    #expect(runtime.checked)
}

@Test func providerSnapshotPrefersOnDeviceThenCloudDefaults() {
    var snapshot = ProviderDiscovery.Snapshot()
    #expect(snapshot.availability("ollama:llama3.2") == .unknown)
    snapshot.checked = true
    #expect(snapshot.empty)
    snapshot.keyed = ["openai"]
    snapshot.models["openai"] = ["openai:text-embedding-3-small", "openai:whisper-1", "openai:gpt-4o", "openai:gpt-4.1-mini-2025-04-14"]
    #expect(!snapshot.empty)
    #expect(snapshot.preferredModel(recent: []) == "openai:gpt-4.1-mini-2025-04-14")
    #expect(snapshot.availability("ollama:llama3.2") == .offline)
    #expect(snapshot.availability("claude:claude-haiku-4") == .missingKey)
    #expect(snapshot.availability("demo.standard") == .unsupported)
    snapshot.models["ollama"] = ["ollama:nomic-embed-text", "ollama:qwen3:4b"]
    #expect(snapshot.preferredModel(recent: []) == "ollama:qwen3:4b")
    #expect(snapshot.availability("ollama:llama3.2") == .notInstalled)
    // A recently used model that still runs wins over the provider order.
    #expect(snapshot.preferredModel(recent: ["ollama:llama3.2", "openai:gpt-4o"]) == "openai:gpt-4o")
}

@Test @MainActor func discoveryMovesOnlySessionsWithoutWorkToAvailableModels() async {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false,
                               listModels: { provider in
                                   guard provider == "gemini" else { throw ProviderFailure.unavailable }
                                   return ["gemini:gemini-2.5-flash", "gemini:gemini-2.5-pro"]
                               },
                               hasKey: { $0 == "gemini" })
    store.navigate(.chat)
    let started = store.session.id
    store.setDraft(started, "Earlier question")
    _ = store.submit(started)
    store.navigate(.translate)
    let blank = store.session.id
    await store.discoverProviders().value
    #expect(store.providers.checked && !store.providers.empty)
    #expect(store.session(blank)?.model == "gemini:gemini-2.5-flash")
    #expect(store.session(started)?.model == "ollama:llama3.2")
    #expect(store.availableModels.contains("gemini:gemini-2.5-pro"))
    store.newSession()
    #expect(store.session.model == "gemini:gemini-2.5-flash")
}

@Test @MainActor func ollamaDiscoveryAndRefreshPublishNamesAndSizesTogether() async {
    actor Catalog {
        var calls = 0
        func list(_ provider: String) throws -> ModelCatalog.Listing {
            guard provider == "ollama" else { throw ProviderFailure.unavailable }
            calls += 1
            let names = calls < 3 ? ["ollama:a"] : []
            return .init(models: names, sizes: names.isEmpty ? [:] : ["ollama:a": Int64(calls * 100)])
        }
    }
    let catalog = Catalog()
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false,
                               listCatalog: { try await catalog.list($0) }, hasKey: { _ in false })
    await store.discoverProviders().value
    #expect(store.localModels == ["ollama:a"] && store.providers.ollamaSizes == ["ollama:a": 100])
    await store.refreshModels(provider: "ollama")
    #expect(store.localModels == ["ollama:a"] && store.providers.ollamaSizes == ["ollama:a": 200])
    await store.refreshModels(provider: "ollama")
    #expect(store.localModels.isEmpty && store.providers.ollamaSizes.isEmpty)
    #expect(await catalog.calls == 3)
}

@Test @MainActor func discoveryWithNothingAvailableKeepsModelsAndReportsEmpty() async {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false,
                               listModels: { _ in throw ProviderFailure.unavailable }, hasKey: { _ in false })
    let model = store.session.model
    await store.discoverProviders().value
    #expect(store.providers.empty)
    #expect(store.preferredModel == nil)
    #expect(store.session.model == model)
    #expect(store.providers.availability(model) == .offline)
}

@Test func unreachableLocalRuntimeFailsAsOfflineNotGeneric() {
    #expect(WorkbenchStore.failureCode(URLError(.cannotConnectToHost), model: "ollama:qwen3:4b") == "providerOffline")
    #expect(WorkbenchStore.failureCode(ProviderFailure.unavailable, model: "lmstudio:gemma") == "providerOffline")
    #expect(WorkbenchStore.failureCode(URLError(.timedOut), model: "openai:gpt-4o") == "providerError")
    #expect(WorkbenchStore.failureCode(CloudFailure.missingKey, model: "openai:gpt-4o") == "providerMissingKey")
}

@Test func dictionaryAcceptsJSONInsideAMarkdownFence() {
    let json = #"{"headword":"serendipity","pronunciation":"/ˌserənˈdɪpɪti/","meaning":"chance","translations":[{"text":"sự tình cờ","pronunciation":"sự tình cờ"}]}"#
    #expect(DictionaryEntry.extractJSON("```json\n" + json + "\n```") == json)
    #expect(DictionaryEntry.extractJSON("Here you go:\n" + json + "\nHope it helps") == json)
    #expect(DictionaryEntry.parse("```json\n" + json + "\n```")?.headword == "serendipity")
    #expect(DictionaryEntry.extractJSON("not json") == "not json")
}

@Test func imageGenerationUsesAnyKeyedImageProvider() {
    #expect(ImageGeneration.provider(for: "gemini:gemini-2.5-flash", hasKey: { _ in true }) == "gemini")
    #expect(ImageGeneration.provider(for: "claude:claude-haiku-4-5", hasKey: { $0 == "openai" }) == "openai")
    #expect(ImageGeneration.provider(for: "ollama:qwen3:4b", hasKey: { $0 == "gemini" }) == "gemini")
    #expect(ImageGeneration.provider(for: "openai:gpt-4o", hasKey: { $0 == "gemini" }) == "gemini")
    #expect(ImageGeneration.provider(for: "claude:claude-haiku-4-5", hasKey: { _ in false }) == nil)
}

@Test func refusedImageRequestsExplainTheModelCannotReadImages() {
    #expect(CloudFailure.http(400) == .rejected && CloudFailure.http(503) == .network)
    #expect(WorkbenchStore.failureCode(CloudFailure.rejected, model: "openai:gpt-3.5-turbo", images: true) == "imageModelUnsupported")
    #expect(WorkbenchStore.failureCode(CloudFailure.rejected, model: "openai:gpt-3.5-turbo") == "providerRejected")
    #expect(WorkbenchStore.failureCode(CloudFailure.authentication, model: "openai:gpt-4o", images: true) == "providerAuthError")
}

@Test func providerRejectionKeepsOnlyTheProvidersMessage() {
    let body = Data(#"{"error":{"message":"The model `gpt-image-1` does not exist\nor you do not have access.","type":"invalid_request_error"}}"#.utf8)
    #expect(ProviderRejection.message(body) == "The model `gpt-image-1` does not exist or you do not have access.")
    #expect(ProviderRejection.message(Data("<html>bad gateway</html>".utf8)) == "")
    #expect(WorkbenchStore.failureCode(ProviderRejection(failure: .rejected, detail: "x"), model: "claude:claude-haiku-4-5", images: true) == "imageModelUnsupported")
}

@Test func imageGenerationPicksAnImageModelTheAccountLists() {
    let listed = ["openai:gpt-4o", "openai:gpt-image-1", "openai:gpt-image-1-mini", "openai:gpt-image-1.5", "gemini:imagen-4.0", "gemini:gemini-2.5-flash-image"]
    #expect(ImageGeneration.imageModel(provider: "openai", selected: "gpt-4o", available: listed) == "gpt-image-1.5")
    #expect(ImageGeneration.imageModel(provider: "openai", selected: "gpt-image-1-mini", available: listed) == "gpt-image-1-mini")
    #expect(ImageGeneration.imageModel(provider: "gemini", selected: "", available: listed) == "gemini-2.5-flash-image")
    #expect(ImageGeneration.imageModel(provider: "openai", selected: "", available: []) == "gpt-image-1")
}

@Test @MainActor func speechRecognitionDefaultsToAnyKeyedProvider() async {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false,
                               listModels: { _ in throw ProviderFailure.unavailable }, hasKey: { $0 == "groq" })
    #expect(store.speechProvider == "auto")
    await store.discoverProviders().value
    #expect(store.providers.speechReady("auto"))
    #expect(store.providers.speechReady("groq") && !store.providers.speechReady("openai"))
    store.speechProvider = "openai"
    #expect(store.speechProvider == "openai")
    #expect(Interpretation.speechFailure(CloudFailure.missingKey) == "providerMissingKey")
    #expect(Interpretation.speechFailure(URLError(.notConnectedToInternet)) == "providerNetworkError")
    #expect(Interpretation.speechFailure(ProviderFailure.oversizedResponse) == "audioError")
}

@Test func transcriptionUsesTheBestModelTheAccountLists() {
    #expect(SpeechProvider.transcriptionModel([]) == "whisper-1")
    #expect(SpeechProvider.transcriptionModel(["openai:whisper-1", "openai:gpt-4o-mini-transcribe"]) == "gpt-4o-mini-transcribe")
    #expect(SpeechProvider.transcriptionModel(["openai:gpt-4o-mini-transcribe", "openai:gpt-4o-transcribe"]) == "gpt-4o-transcribe")
}

@Test func voiceGateIgnoresSteadyRoomNoiseAndClosesAtAPause() {
    var gate = VoiceGate()
    // A fan at -38 dB (above the old fixed -42 dB threshold) is learned as the floor.
    for _ in 0..<300 { #expect(gate.feed(-38) != .finish) }
    #expect(!gate.heard)
    // Speech 15 dB above the floor for two seconds, then a pause, closes the utterance.
    for _ in 0..<20 { #expect(gate.feed(-23) == .none) }
    #expect(gate.heard)
    var events: [VoiceGate.Event] = []
    for _ in 0..<10 { events.append(gate.feed(-38)) }
    #expect(events.contains(.finish))
}

@Test func voiceGateDropsClicksAndSplitsLongSpeechAtAGap() {
    var gate = VoiceGate()
    for _ in 0..<10 { _ = gate.feed(-70) }
    // A 0.1 s click is not an utterance.
    _ = gate.feed(-30)
    var events: [VoiceGate.Event] = []
    for _ in 0..<10 { events.append(gate.feed(-70)) }
    #expect(events.contains(.discard) && !events.contains(.finish))
    // Typing: short taps every 0.4 s for 8 s keep the clip open but are not speech.
    events = []
    for i in 0..<80 { events.append(gate.feed(i % 4 == 0 ? -30 : -70)) }
    for _ in 0..<10 { events.append(gate.feed(-70)) }
    #expect(events.contains(.discard) && !events.contains(.finish))
    // Continuous speech past 12 s closes at the next short gap, before the 25 s cap.
    var finished = 0.0
    for i in 0..<250 {
        let gap = i >= 140 && i % 30 < 5
        if gate.feed(gap ? -70 : -30) == .finish { finished = Double(i) * VoiceGate.frame; break }
    }
    #expect(finished >= VoiceGate.longClip && finished < VoiceGate.maximum)
    #expect(VoiceGate.meaningful("Hello.") && VoiceGate.meaningful("Xin chào") && !VoiceGate.meaningful(" ... ") && !VoiceGate.meaningful("."))
}

@Test func voiceGateKeepsQuietSpeechInANoisyRoomAsOneUtterance() {
    // Levels measured on a real Mac: room noise flickers between -27 and -34 dB while a
    // speaker's voice is only -20…-29 dB. A 16 s sentence must stay one utterance.
    let noise = [-31, -28, -33, -30, -27.5, -32, -29, -34], speech = [-23, -25, -22, -26, -24, -28.8, -21, -24.5, -23.5, -25.5]
    var gate = VoiceGate(), events: [VoiceGate.Event] = []
    for i in 0..<60 { events.append(gate.feed(noise[i % noise.count])) }
    #expect(!events.contains(.finish))
    events = []
    for i in 0..<160 { events.append(gate.feed(speech[i % speech.count])) }
    #expect(events.allSatisfy { $0 == .none })
    for i in 0..<20 { events.append(gate.feed(noise[i % noise.count])) }
    #expect(events.filter { $0 != .none } == [.finish])
}

@Test func quickTranslatePairRoutesTextAlreadyInThePrimaryLanguage() {
    let off = QuickTranslatePreferences(primary: "vi")
    #expect(off.target(detected: "vi") == "vi" && off.target(detected: "en") == "vi")
    let pair = QuickTranslatePreferences(primary: "vi", secondary: "en")
    #expect(pair.target(detected: "vi") == "en" && pair.target(detected: "ja") == "vi" && pair.target(detected: nil) == "vi")
    #expect(QuickTranslatePreferences(primary: "zh", secondary: "en").target(detected: "zh-TW") == "en")
    // Choosing the secondary as primary swaps the pair.
    #expect(pair.choosing(primary: "en") == QuickTranslatePreferences(primary: "en", secondary: "vi"))
    #expect(pair.choosing(primary: "ja") == QuickTranslatePreferences(primary: "ja", secondary: "en"))
    #expect(TextLanguage.detect("Xin chào, cuộc họp bắt đầu lúc chín giờ sáng nay.") == "vi")
    #expect(TextLanguage.detect("Good morning, the meeting starts at nine.") == "en")
    #expect(TextLanguage.detect("会議は午前九時に始まります。") == "ja")
}

@Test @MainActor func quickTranslatePairDefaultsToTheTranslateTargetAndPersists() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("workspace.json")
    let store = WorkbenchStore(persistence: FilePersistence(url: url))
    #expect(store.quickTranslate.secondary == nil && NativeResources.shared.nativeLanguages.contains(store.quickTranslate.primary))
    store.quickTranslate = QuickTranslatePreferences(primary: "ja", secondary: "en")
    store.quickTranslate = QuickTranslatePreferences(primary: "ja", secondary: "ja")   // invalid: ignored
    #expect(WorkbenchStore(persistence: FilePersistence(url: url)).quickTranslate == QuickTranslatePreferences(primary: "ja", secondary: "en"))
}

@Test func launcherRanksNamePrefixThenWordThenAnywhereWithRecentFirst() {
    let apps = ["Safari", "System Settings", "Photos", "Visual Studio Code", "Messages", "Notes", "Font Book"].map { LauncherApplication(id: "/Applications/\($0).app", name: $0) }
    let names = { (query: String, recent: [String]) in LauncherRanking.applications(apps, query: query, recent: recent).map(\.name) }
    #expect(names("s", []) == ["Safari", "System Settings", "Visual Studio Code", "Notes", "Photos", "Messages"])
    #expect(names("set", []) == ["System Settings"])
    #expect(names("code", []) == ["Visual Studio Code"])
    #expect(names("s", ["/Applications/System Settings.app"]).first == "System Settings")
    #expect(names("", ["/Applications/Notes.app", "/Applications/Safari.app"]) == ["Notes", "Safari"])
    #expect(names("zzz", []).isEmpty)
}

@Test func applicationInventoryReportsUnverifiedPathsAndPreservesProtectedApps() throws {
    // The inventory insists on canonical paths; /var/folders is itself a link.
    let temporary = realpath(FileManager.default.temporaryDirectory.path, nil)!; defer { free(temporary) }
    let root = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func app(_ name: String, id: String, at folder: URL) throws {
        let contents = folder.appendingPathComponent(name + ".app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
    }
    let installed = root.appendingPathComponent("Applications"), elsewhere = root.appendingPathComponent("Cryptex")
    try app("Fixture", id: "dev.viezan.fixture", at: installed)
    try app("Linked", id: "dev.viezan.linked", at: elsewhere)
    try FileManager.default.createSymbolicLink(at: installed.appendingPathComponent("Linked.app"), withDestinationURL: elsewhere.appendingPathComponent("Linked.app"))
    let scan = { try ApplicationFiles.scan(roots: [installed.path], home: root.path) }
    let clean = try scan()
    #expect(clean.issues.isEmpty)
    #expect(Set(clean.applications.map(\.bundleID)) == ["dev.viezan.fixture", "dev.viezan.linked"])
    #expect(clean.applications.first { $0.bundleID == "dev.viezan.fixture" }?.blocked == nil)
    #expect(clean.applications.first { $0.bundleID == "dev.viezan.linked" }?.blocked == "appProtected")

    let empty = installed.appendingPathComponent("Empty.app"), gone = installed.appendingPathComponent("Gone.app")
    try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
    let harmless = try scan()
    #expect(harmless.issues == [.init(path: empty.path, reason: .notAnApp, installRoots: [.init(path: installed.path)])])
    #expect(harmless.issues.first?.blocking == false)
    #expect(harmless.blockingIssueCount == 0)
    #expect(harmless.applications.contains { $0.bundleID == "dev.viezan.fixture" && $0.blocked == nil })
    #expect(harmless.applications.first { $0.bundleID == "dev.viezan.linked" }?.blocked == "appProtected")
    let alias = root.appendingPathComponent("Alias")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: installed)
    #expect(try ApplicationFiles.scan(roots: [alias.path]).issues.contains(.init(path: alias.path + "/Empty.app", reason: .invalidBundle)))

    func expectInvalidBundle() throws {
        let result = try scan()
        #expect(result.issues == [.init(path: empty.path, reason: .invalidBundle, installRoots: [.init(path: installed.path)])])
        #expect(result.issues.first?.blocking == true)
        #expect(result.applications.first { $0.bundleID == "dev.viezan.fixture" }?.blocked == "appIncomplete")
        #expect(result.applications.first { $0.bundleID == "dev.viezan.linked" }?.blocked == "appProtected")
    }
    let contents = empty.appendingPathComponent("Contents"), plist = contents.appendingPathComponent("Info.plist")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: false)
    try expectInvalidBundle() // Only an empty folder is "not an app".
    if geteuid() != 0 {
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: contents.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: contents.path) }
        try expectInvalidBundle()
    }
    try Data("garbage".utf8).write(to: plist)
    try expectInvalidBundle()
    try app("Empty", id: "nodot", at: installed)
    try expectInvalidBundle()
    try FileManager.default.removeItem(at: contents)
    try Data().write(to: contents) // ENOTDIR when looking up Contents/Info.plist.
    try expectInvalidBundle()
    try FileManager.default.removeItem(at: contents)
    try FileManager.default.createSymbolicLink(at: contents, withDestinationURL: root.appendingPathComponent("missing"))
    try expectInvalidBundle()
    try FileManager.default.removeItem(at: contents)
    let flatPlist = empty.appendingPathComponent("Info.plist")
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Empty"], format: .xml, options: 0).write(to: flatPlist)
    try expectInvalidBundle()
    try FileManager.default.removeItem(at: flatPlist)
    try FileManager.default.createDirectory(at: empty.appendingPathComponent("Wrapper"), withIntermediateDirectories: false)
    try expectInvalidBundle()
    try FileManager.default.removeItem(at: empty)
    try app("Empty", id: "dev.viezan.reinstalled", at: installed)
    let repaired = try scan()
    #expect(repaired.issues.isEmpty)
    #expect(repaired.applications.contains { $0.bundleID == "dev.viezan.reinstalled" && $0.blocked == nil })
    try FileManager.default.createSymbolicLink(at: gone, withDestinationURL: root.appendingPathComponent("unmounted/missing.app"))
    let broken = try scan()
    #expect(broken.issues == [.init(path: gone.path, reason: .brokenLink, installRoots: [.init(path: installed.path)])])
    #expect(broken.issues.first?.blocking == true)
    #expect(broken.applications.allSatisfy { $0.blocked != nil })
    try FileManager.default.removeItem(at: gone)
    #expect(try scan().issues.isEmpty)
    for i in 0..<51 { try FileManager.default.createDirectory(at: installed.appendingPathComponent("\(i).app"), withIntermediateDirectories: false) }
    let onlyFolders = try scan()
    #expect(onlyFolders.issues.count == 50)
    #expect(onlyFolders.applications.contains { $0.bundleID == "dev.viezan.fixture" && $0.blocked == nil })
    try FileManager.default.createSymbolicLink(at: gone, withDestinationURL: root.appendingPathComponent("unmounted/missing.app"))
    let capped = try scan()
    #expect(capped.issues.count == 50)
    #expect(capped.issues.first == .init(path: gone.path, reason: .brokenLink, installRoots: [.init(path: installed.path)]))
    #expect(capped.issues.dropFirst().allSatisfy { !$0.blocking })
    #expect(capped.blockingIssueCount == 1)
    #expect(capped.applications.first { $0.bundleID == "dev.viezan.fixture" }?.blocked == "appIncomplete")
    for i in 0..<50 { try FileManager.default.createSymbolicLink(at: installed.appendingPathComponent("Late\(i).app"), withDestinationURL: root.appendingPathComponent("unmounted/missing.app")) }
    let allBlocking = try scan()
    #expect(allBlocking.blockingIssueCount == 51)
    #expect(allBlocking.issues.count == 50 && allBlocking.issues.allSatisfy(\.blocking))
}

@Test func brokenLinkToARemovedAppDoesNotLockOtherApps() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("Launcher").path); try? fm.removeItem(at: root) }
    let installed = root.appendingPathComponent("Applications"), launcher = root.appendingPathComponent("Launcher")
    let contents = installed.appendingPathComponent("Kept.app/Contents"), link = installed.appendingPathComponent("Client.app")
    for dir in [contents, launcher] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.viezan.kept", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    func scan() throws -> (applications: [InstalledApplication], issues: [ApplicationScanIssue], blockingIssueCount: Int) {
        try ApplicationFiles.scan(roots: [installed.path], home: root.path)
    }
    func kept(_ result: (applications: [InstalledApplication], issues: [ApplicationScanIssue], blockingIssueCount: Int)) -> String? {
        result.applications.first { $0.bundleID == "dev.viezan.kept" }?.blocked
    }
    // The launcher folder is still there and readable, and the app it held is gone.
    try fm.createSymbolicLink(at: link, withDestinationURL: launcher.appendingPathComponent("Client.app"))
    let removed = try scan()
    #expect(removed.issues == [.init(path: link.path, reason: .brokenLink, targetGone: true, installRoots: [.init(path: installed.path)])])
    #expect(removed.issues.first?.blocking == false)
    #expect(removed.blockingIssueCount == 0)
    #expect(kept(removed) == nil)
    #expect(ApplicationFiles.trashableIssue(removed.issues[0].id, in: removed.issues, home: root.path, installRoots: [.init(path: installed.path)])?.path == link.path)
    // A relative link resolves from the link's own folder.
    try fm.removeItem(at: link)
    try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../Launcher/Client.app")
    #expect(try scan().blockingIssueCount == 0)
    // An unreadable parent cannot show that the app is gone.
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: launcher.path)
    let hidden = try scan()
    #expect(hidden.issues == [.init(path: link.path, reason: .brokenLink, installRoots: [.init(path: installed.path)])])
    #expect(hidden.blockingIssueCount == 1)
    #expect(kept(hidden) == "appIncomplete")
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)
    // Neither can a parent that is missing, as with an unmounted volume.
    try fm.removeItem(at: link)
    try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("Unmounted/Client.app"))
    #expect(try scan().blockingIssueCount == 1)
    // A target that exists but is not an app still blocks.
    try fm.removeItem(at: link)
    try fm.createSymbolicLink(at: link, withDestinationURL: launcher)
    #expect(try scan().issues == [.init(path: link.path, reason: .brokenLink, installRoots: [.init(path: installed.path)])])
}

@Test func applicationInventoryTrashRequiresTheSameIssueInAnInstallRoot() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let installed = root.appendingPathComponent("Applications")
    let empty = installed.appendingPathComponent("Empty.app"), invalid = installed.appendingPathComponent("Invalid.app")
    let contents = invalid.appendingPathComponent("Contents"), plist = contents.appendingPathComponent("Info.plist")
    let link = installed.appendingPathComponent("Gone.app"), outside = root.appendingPathComponent("Outside.app")
    for dir in [empty, contents, outside] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try Data("garbage".utf8).write(to: plist)
    try fm.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("missing"))
    let issues = try ApplicationFiles.scan(roots: [installed.path], home: root.path).issues
    func target(_ issue: ApplicationScanIssue, in recorded: [ApplicationScanIssue]) -> String? {
        ApplicationFiles.trashableIssue(issue.id, in: recorded, home: root.path)?.path
    }
    let emptyIssue = try #require(issues.first { $0.path == empty.path })
    let invalidIssue = try #require(issues.first { $0.path == invalid.path })
    let brokenLink = try #require(issues.first { $0.path == link.path })
    #expect(target(emptyIssue, in: issues) == empty.path)
    #expect(target(invalidIssue, in: issues) == invalid.path)
    #expect(target(brokenLink, in: issues) == link.path)
    #expect(target(emptyIssue, in: []) == nil)
    let outsideIssue = ApplicationScanIssue(path: outside.path, reason: .notAnApp)
    #expect(target(outsideIssue, in: [outsideIssue]) == nil)
    for reason in [ApplicationScanIssue.Reason.unreadable, .scanLimit] {
        let issue = ApplicationScanIssue(path: empty.path, reason: reason)
        #expect(target(issue, in: [issue]) == nil)
    }

    // Even two removable reasons are different confirmations.
    try fm.removeItem(at: contents)
    #expect(target(invalidIssue, in: issues) == nil)
    let emptyIssues = try ApplicationFiles.scan(roots: [installed.path], home: root.path).issues
    #expect(target(invalidIssue, in: emptyIssues) == nil) // A rescan while the confirmation is open.
    let leftover = try #require(emptyIssues.first { $0.path == invalid.path })
    try fm.createDirectory(at: contents, withIntermediateDirectories: false)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.viezan.repaired", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: plist)
    #expect(try ApplicationFiles.scan(roots: [installed.path], home: root.path).applications.contains { $0.path == invalid.path })
    #expect(target(invalidIssue, in: issues) == nil)
    #expect(target(leftover, in: emptyIssues) == nil)
    try fm.removeItem(at: empty)
    try fm.createSymbolicLink(at: empty, withDestinationURL: outside)
    #expect(target(emptyIssue, in: issues) == nil)
}

@Test func applicationBrokenLinkTrashRequiresADirectChildAndTheSameClassification() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let installed = root.appendingPathComponent("Install"), nested = installed.appendingPathComponent("Nested")
    let target = root.appendingPathComponent("Target.app"), link = installed.appendingPathComponent("Linked.app")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    for entry in [link, nested.appendingPathComponent("Nested.app"), root.appendingPathComponent("Outside.app")] {
        try fm.createSymbolicLink(at: entry, withDestinationURL: target)
    }
    let roots = [ApplicationInstallRoot(path: installed.path)]
    let scanned = try ApplicationFiles.scan(roots: [installed.path], installRoots: roots).issues
    let issue = ApplicationScanIssue(path: link.path, reason: .brokenLink, targetGone: true, installRoots: roots)
    #expect(ApplicationFiles.trashableIssue(issue.id, in: scanned, installRoots: roots) == issue)
    try ApplicationFiles.policy(link.path, isLink: true, installRoots: roots)
    #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(link.path, installRoots: roots) }
    #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(link.path, missing: true, isLink: true, installRoots: roots) }
    for path in [nested.appendingPathComponent("Nested.app").path, root.appendingPathComponent("Outside.app").path] {
        let other = ApplicationScanIssue(path: path, reason: .brokenLink)
        #expect(ApplicationFiles.trashableIssue(other.id, in: [other], installRoots: roots) == nil)
        #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(path, isLink: true, installRoots: roots) }
    }
    let launcher = [ApplicationInstallRoot(path: installed.path, isLauncher: true)]
    #expect(ApplicationFiles.trashableIssue(issue.id, in: scanned, installRoots: launcher) == issue)
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: installed.path)
    #expect(ApplicationFiles.trashableIssue(issue.id, in: scanned, installRoots: launcher) == nil)
    #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(link.path, isLink: true, installRoots: launcher) }
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: installed.path)
    let contents = target.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.viezan.linktarget", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    #expect(try ApplicationFiles.scan(roots: [installed.path], installRoots: roots).applications.contains { $0.path == link.path })
    #expect(ApplicationFiles.trashableIssue(issue.id, in: scanned, installRoots: roots) == nil)
    try fm.removeItem(at: link)
    try ApplicationFiles.policy(link.path, missing: true, isLink: true, installRoots: roots)
    let alias = root.appendingPathComponent("Alias")
    try fm.createSymbolicLink(at: alias, withDestinationURL: installed)
    #expect(throws: StorageFailure.self) {
        try ApplicationFiles.policy(alias.appendingPathComponent("Linked.app").path, missing: true, isLink: true, installRoots: [.init(path: alias.path)])
    }
}

@Test func applicationLinkSnapshotSurvivesRenameAndDetectsRetargeting() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let link = root.appendingPathComponent("Fixture.app").path, moved = root.appendingPathComponent("Moved.app").path
    try fm.createSymbolicLink(atPath: link, withDestinationPath: "one")
    let snapshot = try ApplicationFiles.linkSnapshot(link)
    var st = stat()
    #expect(lstat(link, &st) == 0)
    #expect(snapshot.device == st.st_dev && snapshot.inode == st.st_ino && snapshot.bytes == 0)
    #expect(throws: StorageFailure.self) { try ApplicationFiles.snapshot(link) }
    try fm.moveItem(atPath: link, toPath: moved)
    #expect(try ApplicationFiles.linkSnapshot(moved) == snapshot)
    try fm.createSymbolicLink(atPath: link, withDestinationPath: "two")
    #expect(try ApplicationFiles.linkSnapshot(link).digest != snapshot.digest)
    try Data("content".utf8).write(to: root.appendingPathComponent("two"))
    let before = try ApplicationFiles.linkSnapshot(link)
    try Data("new content".utf8).write(to: root.appendingPathComponent("two"))
    #expect(try ApplicationFiles.linkSnapshot(link) == before)
    #expect(throws: StorageFailure.self) { try ApplicationFiles.linkSnapshot(root.path) }
}

@Test func applicationJournalReadsItemsSavedBeforeLinkSupport() throws {
    let json = #"[{"id":"old","appName":"Fixture","action":"uninstall","created":1,"items":[{"id":"item","path":"/fixture/Old.app","status":"trashed","snapshot":{"device":1,"inode":2,"digest":"old","bytes":512}}]}]"#
    let journals = try JSONDecoder().decode([ApplicationJournal].self, from: Data(json.utf8))
    let item = try #require(journals.first?.items.first)
    #expect(item.isLink == nil && item.bytes == 512 && item.status == "trashed")
}

@MainActor @Test func applicationJournalRecoversOnlyTheRecordedLinkFromAReceipt() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let trash = root.appendingPathComponent("Trash"), source = root.appendingPathComponent("Fixture.app")
    try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    try fm.createSymbolicLink(atPath: source.path, withDestinationPath: "../missing")
    let snapshot = try ApplicationFiles.linkSnapshot(source.path)
    let link = ApplicationJournal.Item(path: source.path, snapshot: snapshot, isLink: true)
    let ordinary = ApplicationJournal.Item(path: source.path, snapshot: snapshot)
    let journal = ApplicationJournal(appName: "Fixture", action: "uninstall", items: [link, ordinary])
    try JSONEncoder().encode([journal]).write(to: root.appendingPathComponent("journal.json"))
    let moved = trash.appendingPathComponent("Fixture.app")
    try fm.moveItem(at: source, to: moved)
    for item in journal.items {
        try JSONEncoder().encode(["path": moved.path]).write(to: root.appendingPathComponent(journal.id + "-" + item.id + ".json"))
    }
    let recovered = try #require(Applications(journalDirectory: root).journals.first)
    #expect(recovered.items.map(\.status) == ["trashed", "pending"])
    #expect(recovered.items[0].trashPath == moved.path && recovered.items[0].trashSnapshot == snapshot)
    try fm.removeItem(at: moved)
    try fm.createSymbolicLink(atPath: moved.path, withDestinationPath: "../different")
    #expect(Applications(journalDirectory: root).journals.first?.items.first?.status == "pending")
}

@Test func linkMoveStopsWhenDestinationIdentityCannotBeRead() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../../native/files")
    let fixture = root.appendingPathComponent("verify-move")
    let build = try NativeCommand.run(URL(fileURLWithPath: "/usr/bin/swiftc"), [
        sources.appendingPathComponent("LinkEntry.swift").path, sources.appendingPathComponent("tests/main.swift").path,
        "-module-cache-path", root.appendingPathComponent("modules").path, "-o", fixture.path,
    ], timeout: 120)
    try #require(build.status == 0)
    let source = root.appendingPathComponent("source"), destination = root.appendingPathComponent("destination")
    try fm.createSymbolicLink(atPath: source.path, withDestinationPath: "fixture-target")
    let before = try ApplicationFiles.linkSnapshot(source.path)
    let reply = try NativeCommand.run(fixture, [source.path, destination.path, String(before.device), String(before.inode)])
    try #require(reply.status == 0)
    #expect((try? ApplicationFiles.linkSnapshot(destination.path)) == before)
    var metadata = stat()
    #expect(lstat(source.path, &metadata) == -1 && errno == ENOENT)
}

private var canTestSystemTrash: Bool {
    guard FileManager.default.isExecutableFile(atPath: "/usr/bin/swiftc"),
          let trash = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: FileManager.default.temporaryDirectory, create: false) else { return false }
    return access(trash.path, W_OK | X_OK) == 0
        && (try? NativeCommand.run(URL(fileURLWithPath: "/usr/bin/swiftc"), ["--version"]).status) == 0
}

@Test(.enabled(if: canTestSystemTrash, "Requires swiftc and access to the user's Trash"))
func applicationHelperTrashesAndRestoresOnlyTheFixtureLink() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    var repo = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { repo.deleteLastPathComponent() }
    let helper = root.appendingPathComponent("viezan-fs")
    let build = try NativeCommand.run(URL(fileURLWithPath: "/usr/bin/swiftc"), ["-O", repo.appendingPathComponent("native/files/LinkEntry.swift").path, repo.appendingPathComponent("native/files/main.swift").path, "-module-cache-path", root.appendingPathComponent("modules").path, "-o", helper.path, "-framework", "AppKit"], timeout: 120)
    try #require(build.status == 0)
    let source = root.appendingPathComponent("ViezanLinkFixture-" + UUID().uuidString + ".app")
    let target = root.appendingPathComponent("target"), receipt = root.appendingPathComponent("receipt.json")
    let trash = try fm.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: root, create: false)
    try fm.createDirectory(at: source, withIntermediateDirectories: false)
    var st = stat()
    try #require(lstat(source.path, &st) == 0)
    #expect(try NativeCommand.run(helper, ["trash-link", source.path, String(st.st_dev), String(st.st_ino), receipt.path]).status != 0)
    try fm.removeItem(at: source)
    try fm.createSymbolicLink(at: source, withDestinationURL: target)
    let snapshot = try ApplicationFiles.linkSnapshot(source.path)
    let device = String(snapshot.device), inode = String(snapshot.inode)
    #expect(try NativeCommand.run(helper, ["trash-link", source.path, device, "0", receipt.path]).status != 0)
    for hasTarget in [false, true] {
        if hasTarget { try Data("keep".utf8).write(to: target) }
        let result = try NativeCommand.run(helper, ["trash-link", source.path, device, inode, receipt.path])
        let recorded = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: receipt))
        let moved = try #require(recorded["path"])
        try #require((moved as NSString).deletingLastPathComponent == trash.path)
        defer {
            var entry = stat()
            if lstat(moved, &entry) == 0, entry.st_mode & S_IFMT == S_IFLNK,
               entry.st_dev == snapshot.device, entry.st_ino == snapshot.inode { unlink(moved) }
        }
        try #require(result.status == 0 && (try JSONDecoder().decode([String: String].self, from: result.output)) == recorded)
        #expect(try ApplicationFiles.linkSnapshot(moved) == snapshot)
        #expect(try fm.destinationOfSymbolicLink(atPath: moved) == target.path)
        try fm.createSymbolicLink(atPath: source.path, withDestinationPath: "occupied")
        #expect(try NativeCommand.run(helper, ["restore-link", moved, source.path, device, inode]).status != 0)
        try #require(try fm.destinationOfSymbolicLink(atPath: source.path) == "occupied")
        try fm.removeItem(at: source)
        try #require(try NativeCommand.run(helper, ["restore-link", moved, source.path, device, inode]).status == 0)
        #expect(try ApplicationFiles.linkSnapshot(source.path) == snapshot)
        if hasTarget { #expect(try Data(contentsOf: target) == Data("keep".utf8)) }
        else { #expect(!fm.fileExists(atPath: target.path)) }
        try fm.removeItem(at: receipt)
    }
}

@Test func applicationFolderHoldingANestedAppStaysBlocking() throws {
    let temporary = realpath(FileManager.default.temporaryDirectory.path, nil)!; defer { free(temporary) }
    let root = URL(fileURLWithPath: String(cString: temporary)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let group = root.appendingPathComponent("Applications/Group.app"), contents = group.appendingPathComponent("Real.app/Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.viezan.nested", "CFBundlePackageType": "APPL"], format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    let scan = try ApplicationFiles.scan(roots: [root.appendingPathComponent("Applications").path], home: root.path)
    #expect(scan.issues == [.init(path: group.path, reason: .invalidBundle, installRoots: [.init(path: group.deletingLastPathComponent().path)])])
    #expect(scan.blockingIssueCount == 1)
}

@Test func applicationLauncherRootsLimitInventoryAndTrashToDirectBundles() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let launcher = root.appendingPathComponent("Riot Games"), client = launcher.appendingPathComponent("Riot Client.app")
    let metadata = launcher.appendingPathComponent("Metadata"), installs = launcher.appendingPathComponent("RiotClientInstalls.json")
    let nested = metadata.appendingPathComponent("Other.app"), embedded = client.appendingPathComponent("Contents/Helper.app")
    let empty = launcher.appendingPathComponent("Empty.app"), outside = root.appendingPathComponent("Riot Games Other/Outside.app")
    for directory in [empty, nested, embedded, outside] { try fm.createDirectory(at: directory, withIntermediateDirectories: true) }
    let id = "com.riotgames.RiotGames.RiotClient"
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        .write(to: client.appendingPathComponent("Contents/Info.plist"))
    try Data().write(to: installs)
    let allowed = [ApplicationInstallRoot(path: launcher.path, isLauncher: true)]
    let scan = { try ApplicationFiles.scan(roots: [launcher.path], installRoots: allowed) }
    let inventory = try scan(), emptyIssue = ApplicationScanIssue(path: empty.path, reason: .notAnApp, installRoots: allowed)
    #expect(inventory.applications.map(\.bundleID) == [id])
    #expect(inventory.applications.contains { $0.path == client.path && $0.blocked == nil })
    #expect(inventory.issues == [emptyIssue])
    #expect(inventory.blockingIssueCount == 0)
    let readOnly = try ApplicationFiles.scan(roots: [launcher.path], installRoots: [])
    #expect(readOnly.applications.first { $0.path == client.path }?.blocked == "appProtected")
    #expect(ApplicationFiles.trashableIssue(emptyIssue.id, in: inventory.issues, installRoots: allowed) == emptyIssue)
    try ApplicationFiles.policy(client.path, installRoots: allowed)
    try ApplicationFiles.policy(launcher.appendingPathComponent("Restored.app").path, missing: true, installRoots: allowed)
    for path in [launcher.path, metadata.path, installs.path, nested.path, embedded.path, outside.path] {
        #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(path, installRoots: allowed) }
    }
    let link = launcher.appendingPathComponent("Linked.app")
    try fm.createSymbolicLink(at: link, withDestinationURL: client)
    #expect(throws: StorageFailure.self) { try ApplicationFiles.policy(link.path, installRoots: allowed) }
    let corrupt = launcher.appendingPathComponent("Damaged.app")
    try fm.createDirectory(at: corrupt.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    let damaged = try scan()
    #expect(!damaged.applications.contains { $0.path == link.path })
    #expect(damaged.applications.first { $0.path == client.path }?.symbolicLinks == [link.path])
    #expect(damaged.applications.first { $0.path == client.path }?.blocked == "appIncomplete")
    #expect(damaged.issues.contains(.init(path: corrupt.path, reason: .invalidBundle, installRoots: allowed)))
    #expect(damaged.blockingIssueCount == 1)
}

@Test func applicationLauncherSkipsMissingRootsAndBlocksLinkedRoots() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: try ApplicationFiles.canonical(fm.temporaryDirectory.path)).appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let shared = root.appendingPathComponent("Shared"), launcher = shared.appendingPathComponent("Riot Games")
    let target = root.appendingPathComponent("Real/Riot Games"), contents = target.appendingPathComponent("Client.app/Contents")
    try fm.createDirectory(at: contents, withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "dev.fixture.client", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
    try fm.createSymbolicLink(at: target.appendingPathComponent("Linked.app"), withDestinationURL: contents.deletingLastPathComponent())
    try fm.createDirectory(at: shared, withIntermediateDirectories: false)
    let scan = { (path: String) in try ApplicationFiles.scan(roots: [path], installRoots: [.init(path: path, isLauncher: true)]) }
    #expect(try scan(launcher.path).issues.isEmpty)
    func expectBlockedRoot(_ path: String) throws {
        let inventory = try scan(path)
        #expect(inventory.applications.isEmpty)
        #expect(inventory.issues == [.init(path: path, reason: .unreadable)])
        #expect(inventory.blockingIssueCount == 1)
    }
    try expectBlockedRoot(target.path + "/.")
    // A root this user does not control is left unmanaged and cannot lock the other install roots.
    func expectSkippedRoot(_ path: String) throws {
        let inventory = try scan(path)
        #expect(inventory.applications.isEmpty && inventory.issues.isEmpty && inventory.blockingIssueCount == 0)
        #expect(!ApplicationInstallRoot(path: path, isLauncher: true).allowsTrash(path + "/Client.app"))
    }
    try fm.createSymbolicLink(at: launcher, withDestinationURL: target)
    try expectSkippedRoot(launcher.path)
    try fm.removeItem(at: launcher)
    try fm.createSymbolicLink(at: launcher, withDestinationURL: root.appendingPathComponent("Missing"))
    try expectSkippedRoot(launcher.path)
    try fm.removeItem(at: launcher)
    try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: target.path)
    try expectSkippedRoot(target.path)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    #expect(try scan(target.path).applications.contains { $0.bundleID == "dev.fixture.client" })
    try fm.removeItem(at: shared)
    try fm.createSymbolicLink(at: shared, withDestinationURL: target.deletingLastPathComponent())
    try expectBlockedRoot(launcher.path)
}

@Test func applicationLauncherRequiresCurrentUserOwnership() {
    let roots = ApplicationInstallRoot.defaults(home: "/fixture")
    #expect(roots.filter(\.isLauncher).map(\.path) == ["/Users/Shared/Riot Games"])
    #expect(Set(roots.filter { !$0.isLauncher }.map(\.path)) == ["/Applications", "/fixture/Applications"])
    let launcher = ApplicationInstallRoot(path: "/fixture/Launcher", isLauncher: true)
    #expect(launcher.ownershipBlock(owner: 501, currentUser: 501) == nil)
    #expect(launcher.ownershipBlock(owner: 502, currentUser: 501) == "appNeedsAdmin")
    #expect(ApplicationInstallRoot(path: "/fixture/Applications").ownershipBlock(owner: 0, currentUser: 501) == nil)
}

@Test func applicationActionReportsInUseOnlyForConfirmedUse() {
    #expect(ApplicationActionFailure.messageKey(for: ApplicationActionFailure.inUse) == "appInUse")
    #expect(ApplicationActionFailure.messageKey(for: StorageFailure.invalidData) == "appActionError")
    #expect(ApplicationActionFailure.messageKey(for: CocoaError(.fileReadNoPermission)) == "appActionError")
}

@Test func directoryWatchersDoNotCountAsUse() {
    let path = "/Applications/Fixture.app"
    func held(_ fields: String) -> Bool { ApplicationFiles.holdsOpenFiles(fields, under: path) }
    #expect(!held(""))
    #expect(!held("p929\nf133\ntDIR\nn\(path)\n")) // UserEventAgent watching the bundle folder.
    #expect(!held("p929\nf133\ntDIR\nn\(path)\np930\nf4\ntDIR\nn\(path)\n"))
    #expect(held("p40\nf9\ntDIR\nn\(path)/Contents\n")) // A folder inside is being walked or locked.
    #expect(held("p40\nfcwd\ntDIR\nn\(path)\n"))
    #expect(held("p40\nftxt\ntREG\nn\(path)/Contents/MacOS/Fixture\n"))
    #expect(held("p929\nf133\ntDIR\nn\(path)\np40\nf7\ntREG\nn\(path)/log\n"))
    #expect(held("p40\nf7\n")) // A descriptor without a type is not assumed idle.
    #expect(held("p40\nf7\ntDIR\n"))
    #expect(held("p40\nf7\np41\ntDIR\nn\(path)\n"))
    #expect(held("p40\nf٣\ntDIR\nn\(path)\n"))
    #expect(held("garbage"))
}

@Test func applicationInventoryReportsScanLimitAndUnreadableDirectory() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let deep = root.appendingPathComponent("1/2/3/4/5/6/7/8/9")
    try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    let limited = try ApplicationFiles.scan(roots: [root.path])
    #expect(limited.issues == [.init(path: deep.path, reason: .scanLimit)])
    #expect(limited.blockingIssueCount == 1)
    if geteuid() != 0 {
        let denied = root.appendingPathComponent("Denied")
        try FileManager.default.createDirectory(at: denied, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o000])
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: denied.path) }
        let unreadable = try ApplicationFiles.scan(roots: [denied.path])
        #expect(unreadable.issues == [.init(path: denied.path, reason: .unreadable)])
        #expect(unreadable.blockingIssueCount == 1)
    }
}

@Test func fanWithoutSpeedAndTargetIsStoppedBySystem() throws {
    func fan(_ json: String) throws -> ThermalSnapshot.Fan { try JSONDecoder().decode(ThermalSnapshot.Fan.self, from: Data(json.utf8)) }
    #expect(try fan(#"{"index":0,"rpm":0,"min":1499,"max":5348,"target":0}"#).stoppedBySystem)
    #expect(try !fan(#"{"index":0,"rpm":0}"#).stoppedBySystem)
    #expect(try !fan(#"{"index":0,"rpm":0,"min":1499,"max":5348,"target":2000}"#).stoppedBySystem)
    #expect(try !fan(#"{"index":0,"rpm":1499,"min":1499,"max":5348,"target":0}"#).stoppedBySystem)
    // Parked fans next to a 95 °C sensor are not "stopped because the Mac is cool".
    let parked = try fan(#"{"index":0,"rpm":0,"min":1499,"max":5348,"target":0}"#)
    #expect(parked.parkedWhileCool(hottest: 45) && !parked.parkedWhileCool(hottest: 95) && !parked.parkedWhileCool(hottest: nil))
}

@Test func thermalSensorsFoldIntoNamedRowsPerGroup() {
    #expect(ThermalSensors.classify("Tp0Y") == .init(group: .cpu, label: "cpu_performance_core"))
    #expect(ThermalSensors.classify("Te02") == .init(group: .cpu, label: "cpu_efficiency_core"))
    #expect(ThermalSensors.classify("TB1T") == .init(group: .other, label: "battery"))
    #expect(ThermalSensors.classify("TCMz") == .init(group: .cpu, label: "cpu_core"))
    #expect(ThermalSensors.classify("Tz9q") == .init(group: .other, label: nil))
    let sensors = [("Tp01", 61.0), ("Tp02", 55.0), ("Te02", 58.0), ("Tg0a", 49.0), ("Tz9q", 80.0), ("TB0T", 31.0)].map { ThermalSnapshot.Sensor(key: $0.0, celsius: $0.1) }
    let rows = ThermalSensors.rows(sensors)
    #expect(rows[.cpu]?.map(\.label) == ["cpu_performance_core", "cpu_efficiency_core"])
    #expect(rows[.cpu]?.first?.max == 61 && rows[.cpu]?.first?.sensors.count == 2 && rows[.cpu]?.first?.average == 58)
    // The unrecognized row goes last even when it is the hottest.
    #expect(rows[.other]?.map(\.label) == ["battery", nil])
    #expect(ThermalSensors.tone(69.9) == "ok" && ThermalSensors.tone(70) == "warm" && ThermalSensors.tone(90) == "hot")
}

@Test func thermalHIDSnapshotDecodesAlongsideLegacySMC() throws {
    let json = """
    {"ok":true,"sensors":[{"key":"Tp01","type":"flt ","celsius":49.5},
    {"key":"hid:NAND CH0 temp","name":"NAND CH0 temp","source":"hid","celsius":36.25}],"fans":[]}
    """
    let snapshot = try JSONDecoder().decode(ThermalSnapshot.self, from: Data(json.utf8))
    let sensors = try #require(snapshot.sensors)
    #expect(sensors.map(\.key) == ["Tp01", "hid:NAND CH0 temp"])
    #expect(sensors.map(\.celsius) == [49.5, 36.25])
    #expect(sensors.map(\.name) == [nil, "NAND CH0 temp"])
    #expect(sensors.map(\.source) == [nil, "hid"])
}

@Test func thermalHIDClassifiesFullProductNames() {
    let cases: [(String?, ThermalSensors.Group, String?)] = [
        ("pACC MTR Temp Sensor0", .cpu, "cpu_performance_core"),
        ("eACC MTR Temp Sensor1", .cpu, "cpu_efficiency_core"),
        ("GPU MTR Temp Sensor0", .gpu, "gpu"),
        ("NAND CH0 temp", .other, "storage"),
        ("gas gauge battery", .other, "battery"),
        ("PMU tdie1", .other, nil),
        (nil, .other, nil),
    ]
    for (name, group, label) in cases {
        let sensor = ThermalSnapshot.Sensor(key: "hid:shortened", celsius: 50, name: name, source: "hid")
        #expect(ThermalSensors.classify(sensor) == .init(group: group, label: label))
    }
}

@Test func thermalHIDRowsFoldWithMatchingSMCLabels() {
    let rows = ThermalSensors.rows([
        .init(key: "Tp01", celsius: 51),
        .init(key: "hid:pACC 0", celsius: 62, name: "pACC 0", source: "hid"),
        .init(key: "hid:pACC 1", celsius: 58, name: "pACC 1", source: "hid"),
        .init(key: "hid:GPU", celsius: 43, name: "GPU", source: "hid"),
        .init(key: "hid:PMU tdie1", celsius: 72, name: "PMU tdie1", source: "hid"),
    ])
    #expect(rows[.cpu]?.map(\.label) == ["cpu_performance_core"])
    #expect(rows[.cpu]?.first?.sensors.map(\.key) == ["hid:pACC 0", "hid:pACC 1", "Tp01"])
    #expect(rows[.gpu]?.map(\.label) == ["gpu"])
    #expect(rows[.other]?.map(\.label) == [nil])
}

@Test func fanPolicyUsesTheDisplayedSMCGroupAndStableTies() {
    let sensors: [ThermalSnapshot.Sensor] = [.init(key: "Tf02", celsius: 77), .init(key: "Tf01", celsius: 77),
                                             .init(key: "TG0D", celsius: 77), .init(key: "Tp01", celsius: 40)]
    let sample = ThermalSnapshot(ok: true, sensors: sensors, fans: nil, model: nil)
    #expect(FanPolicy.temperature(sample, source: "cpu", fan: 0) == 40)
    #expect(FanPolicy.temperature(sample, source: "gpu", fan: 0) == 77)
    for input in [sensors, Array(sensors.reversed())] {
        let rows = ThermalSensors.rows(input)[.gpu] ?? []
        #expect(rows.map(\.label) == ["gpu", "gpu_die"])
        #expect(rows.first?.sensors.map(\.key) == ["Tf01", "Tf02"])
    }
}

@Test func launcherCatalogDistinguishesUnreadableRootsFromAnEmptyCatalog() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let missing = root.appendingPathComponent("missing")
    #expect(throws: CocoaError.self) { try LauncherCatalog.catalog(roots: [missing]) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(try LauncherCatalog.catalog(roots: [missing, root]).isEmpty)
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Sample.app"), withIntermediateDirectories: false)
    #expect(try LauncherCatalog.catalog(roots: [missing, root]).map(\.name) == ["Sample"])
}

@Test func thermalHIDFanPolicyRequiresExactKey() {
    let hid = ThermalSnapshot.Sensor(key: "hid:pACC 0", celsius: 95, name: "pACC 0", source: "hid")
    let both = ThermalSnapshot(ok: true, sensors: [
        .init(key: "Tp01", celsius: 52), .init(key: "TG0D", celsius: 61),
        .init(key: "TB0T", celsius: 67), hid,
    ], fans: nil, model: nil)
    #expect(FanPolicy.temperature(both, source: "cpu", fan: 0) == 52)
    #expect(FanPolicy.temperature(both, source: "gpu", fan: 0) == 61)
    #expect(FanPolicy.temperature(both, source: "all", fan: 0) == 67)
    #expect(FanPolicy.temperature(both, source: "affinity", affinity: [0: [hid.key, "Tp01"]], fan: 0) == 52)
    #expect(FanPolicy.temperature(both, source: "affinity", affinity: [0: [hid.key]], fan: 0) == 67)
    #expect(FanPolicy.temperature(both, source: hid.key, fan: 0) == 95)
    #expect(FanPolicy.temperature(both, source: "pACC 0", fan: 0) == nil)

    let hidOnly = ThermalSnapshot(ok: true, sensors: [hid], fans: nil, model: nil)
    for source in ["cpu", "gpu", "all", "affinity"] {
        #expect(FanPolicy.temperature(hidOnly, source: source, affinity: [0: [hid.key]], fan: 0) == nil)
    }
}

@Test func thermalHIDCalibrationAveragesOnlyRecentSMCReadings() {
    let hid = ThermalSnapshot.Sensor(key: "hid:GPU", celsius: 90, name: "GPU", source: "hid")
    func snapshot(_ celsius: Double) -> ThermalSnapshot {
        ThermalSnapshot(ok: true, sensors: [.init(key: "TG0D", celsius: celsius), hid], fans: nil, model: nil)
    }
    let now = Date()
    let samples = [(now.addingTimeInterval(-20), snapshot(80)), (now, snapshot(51)), (now, snapshot(55))]
    #expect(ThermalMonitor.averageSamples(samples) == ["TG0D": 53])
}

@Test func launcherCurrencyReadsAmountsUnitsAndTargetsLikeTheRenderer() {
    func parse(_ query: String, _ locale: String = "en") -> CurrencyQuery? { LauncherCurrency.parse(query, locale: locale) }
    func money(_ amount: Double, _ from: String, _ to: String? = nil) -> CurrencyQuery { CurrencyQuery(amount: amount, from: from, to: to) }
    for (query, expected) in [("2$", money(2, "USD")), ("$2", money(2, "USD")), ("2 usd", money(2, "USD")), ("2USD", money(2, "USD")), ("100 yen", money(100, "JPY")),
                              ("50€", money(50, "EUR")), ("£ 10", money(10, "GBP")), ("1000₩", money(1000, "KRW")), ("US$ 3", money(3, "USD")),
                              ("2 usd to vnd", money(2, "USD", "VND")), ("2$ in jpy", money(2, "USD", "JPY")), ("2$ → eur", money(2, "USD", "EUR")), ("2$ = eur", money(2, "USD", "EUR")),
                              ("2 usd vnd", money(2, "USD", "VND")), ("$2 vnd", money(2, "USD", "VND")), ("2$ inr", money(2, "USD", "INR")), ("2$ to", money(2, "USD")),
                              ("2 usd to usd", money(2, "USD")), ("1.5 usd", money(1.5, "USD")), ("1,500 usd", money(1500, "USD")), ("1.5m usd", money(1_500_000, "USD")), ("2 krw", money(2, "KRW"))] {
        #expect(parse(query) == expected, "\(query)")
    }
    for (query, expected) in [("2 đô sang yên", money(2, "USD", "JPY")), ("2 do la", money(2, "USD")), ("50.000đ", money(50_000, "VND")), ("50.000 đồng", money(50_000, "VND")),
                              ("1,5 usd", money(1.5, "USD")), ("1.500.000 vnd", money(1_500_000, "VND")), ("500k vnd", money(500_000, "VND")), ("2tr vnd", money(2_000_000, "VND"))] {
        #expect(parse(query, "vi") == expected, "\(query)")
    }
    for (query, expected) in [("100円", money(100, "JPY")), ("100ドル に 円", money(100, "USD", "JPY")), ("1万円", money(10_000, "JPY"))] {
        #expect(parse(query, "ja") == expected, "\(query)")
    }
    for query in ["", "2", "2 + 2", "chat", "2 abc", "1password", "2$ to abc", "2 m", "12 tr", "2 in", "usd", "$", "2$$", "9999999999999999 usd", "2,5,5 usd", String(repeating: "x", count: 61)] {
        #expect(parse(query) == nil, "\(query)")
    }
}

@Test func launcherCurrencyTargetFollowsChoiceThenLanguageButNeverTheTypedCurrency() {
    #expect(LauncherCurrency.defaultTarget(locale: "en", preferred: nil) == "USD")
    #expect(LauncherCurrency.defaultTarget(locale: "vi", preferred: nil) == "VND")
    #expect(LauncherCurrency.defaultTarget(locale: "ja", preferred: "") == "JPY")
    #expect(LauncherCurrency.defaultTarget(locale: "vi", preferred: "JPY") == "JPY")
    #expect(LauncherCurrency.defaultTarget(locale: "vi", preferred: "XXX") == "VND")
    #expect(LauncherCurrency.defaultTarget(locale: "vi", preferred: nil, from: "VND") == "USD")
    #expect(LauncherCurrency.defaultTarget(locale: "en", preferred: nil, from: "USD") == "EUR")
    #expect(LauncherCurrency.defaultTarget(locale: "vi", preferred: "JPY", from: "JPY") == "VND")
    let snapshot = CurrencySnapshot(rates: ["USD": 1, "VND": 25_000, "JPY": 150], updated: 1)
    #expect(snapshot.convert(2, from: "USD", to: "VND")?.value == 50_000)
    #expect(snapshot.convert(300, from: "JPY", to: "USD")?.rate == 1.0 / 150)
    #expect(snapshot.convert(1, from: "USD", to: "EUR") == nil)
}

@Test @MainActor func onlyTheNewestFinishedChatAnswerCanBeRegenerated() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.chat)
    let id = store.session.id
    store.setDraft(id, "First")
    let first = try #require(store.submit(id))
    store.receive(taskID: first.id, attemptID: first.attemptID, chunk: "One", terminal: .succeeded)
    #expect(store.canRetry(try #require(store.workspace.tasks.first { $0.id == first.id })))
    store.setDraft(id, "Second")
    let second = try #require(store.submit(id))
    store.receive(taskID: second.id, attemptID: second.attemptID, chunk: "Two", terminal: .succeeded)
    #expect(!store.canRetry(try #require(store.workspace.tasks.first { $0.id == first.id })))
    store.retry(second.id)
    #expect(store.running(id)?.id == second.id)
    #expect(store.session.messages.last?.text == "")
    #expect(store.session.messages.map(\.text).prefix(3) == ["First", "One", "Second"])
}

@Test @MainActor func smartResetOpensAFreshTurnAfterTheBreakAndKeepsThePreviousOneReachable() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now: Double = 1_000_000
    store.clock = { now }
    store.navigate(.translate)
    let finished = store.session.id
    store.setDraft(finished, "Good evening")
    let task = try #require(store.submit(finished))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Chào buổi tối", terminal: .succeeded)
    // A short break keeps the completed turn.
    store.navigate(.chat); now += 600; store.navigate(.translate)
    #expect(store.session.id == finished)
    #expect(store.resetNotice == nil)
    // Two hours away: a fresh turn with the same pair, the old one one click away.
    store.navigate(.chat); now += WorkbenchStore.resetAfter[.translate]!; store.navigate(.translate)
    #expect(store.session.id != finished)
    #expect(store.session.output.isEmpty && store.session.draft.isEmpty)
    #expect(store.resetNotice == WorkbenchStore.ResetNotice(feature: .translate, previousID: finished))
    store.reopenPrevious()
    #expect(store.session.id == finished)
    #expect(store.resetNotice == nil)
    #expect(store.workspace.sessions.filter { $0.feature == .translate }.count == 1)
    // Drafts are never replaced, and the switch turns the rule off.
    store.setDraft(finished, "Good evening again")
    store.navigate(.chat); now += 10_000; store.navigate(.translate)
    #expect(store.session.id == finished)
    store.smartReset = false
    let dictionary = store.workspace.sessions.first { $0.feature == .dictionary }!.id
    store.setDraft(dictionary, "serendipity"); store.navigate(.dictionary)
    let lookup = try #require(store.submit(dictionary))
    store.receive(taskID: lookup.id, attemptID: lookup.attemptID, chunk: "sự tình cờ may mắn", terminal: .succeeded)
    store.navigate(.chat); now += 10_000; store.navigate(.dictionary)
    #expect(store.session.id == dictionary)
}

@Test @MainActor func openingASessionAfterTheBreakKeepsThatSession() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now: Double = 1_000_000
    store.clock = { now }
    store.navigate(.translate)
    let finished = store.session.id
    store.setDraft(finished, "Good evening")
    let task = try #require(store.submit(finished))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Chào buổi tối", terminal: .succeeded)
    store.navigate(.chat); now += WorkbenchStore.resetAfter[.translate]!
    // Chosen from history or Home: the views select the session, then navigate to its feature.
    store.select(finished); store.navigate(.translate)
    #expect(store.session.id == finished)
    #expect(store.resetNotice == nil)
}

@Test @MainActor func reopeningAPreviousTurnThatWasDeletedOrArchivedKeepsTheFreshTurn() throws {
    for archive in [false, true] {
        let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
        var now: Double = 1_000_000
        store.clock = { now }
        store.navigate(.translate)
        let finished = store.session.id
        store.setDraft(finished, "Good evening")
        let task = try #require(store.submit(finished))
        store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Chào buổi tối", terminal: .succeeded)
        store.navigate(.chat); now += WorkbenchStore.resetAfter[.translate]!; store.navigate(.translate)
        let fresh = store.session.id
        #expect(fresh != finished)
        if archive { store.archiveSession(finished, archived: true) } else { try store.removeSession(finished) }
        store.reopenPrevious()
        #expect(store.resetNotice == nil)
        #expect(store.session.id == fresh)
        _ = try store.workspace.validated()
    }
}

@Test @MainActor func undoingADeleteOfThePreviousTurnDismissesTheResetNotice() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now: Double = 1_000_000
    store.clock = { now }
    store.navigate(.translate)
    let finished = store.session.id
    store.setDraft(finished, "Good evening")
    let task = try #require(store.submit(finished))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Chào buổi tối", terminal: .succeeded)
    store.navigate(.chat); now += WorkbenchStore.resetAfter[.translate]!; store.navigate(.translate)
    #expect(store.resetNotice != nil)
    let removed = try store.removeSession(finished)
    store.restoreSession(removed.session, at: removed.index, comparisons: removed.comparisons, tasks: removed.tasks)
    #expect(store.session.id == finished)
    #expect(store.resetNotice == nil)
}

@Test func shortcutKeyNamesRoundTripThroughTheRegistryFormat() {
    #expect(DesktopIntegration.keyName(code: 17) == "T")
    #expect(DesktopIntegration.keyName(code: 49) == "Space")
    #expect(DesktopIntegration.keyName(code: 53) == nil)
    #expect(DesktopIntegration.isValid("Option+T"))
    #expect(DesktopIntegration.isValid("Control+Option+Space"))
    #expect(!DesktopIntegration.isValid("Shift+T"))
    #expect(!DesktopIntegration.isValid("T"))
    #expect(DesktopIntegration.defaults["launcher"] == "Option+Space")
}

@Test func screenShortcutDefaultIsValid() throws {
    let key = try #require(DesktopIntegration.defaults["translateScreen"])
    #expect(key == "Option+Shift+T")
    #expect(DesktopIntegration.isValid(key))
}

@Test func screenShortcutMergesStoredBindingsInRegistrationOrder() throws {
    let legacy = [NativeShortcut(id: "launcher", key: "Command+L", enabled: false),
                  NativeShortcut(id: "quickChat", key: "Control+Q", enabled: true),
                  NativeShortcut(id: "translateSelection", key: "Command+T", enabled: true)]
    let ids = ["quickChat", "translateSelection", "launcher", "translateScreen"]
    let migrated = try #require(DesktopIntegration.merged(legacy))
    #expect(migrated.map(\.id) == ids)
    #expect(migrated.map(\.key) == ["Control+Q", "Command+T", "Command+L", "Option+Shift+T"])
    #expect(migrated.map(\.enabled) == [true, true, false, false])

    let stored = legacy + [NativeShortcut(id: "translateScreen", key: "Control+S", enabled: true)]
    let restored = try #require(DesktopIntegration.merged(stored))
    #expect(restored.map(\.id) == ids)
    #expect(restored.map(\.key) == ["Control+Q", "Command+T", "Command+L", "Control+S"])
    #expect(restored.map(\.enabled) == [true, true, false, true])
}

@Test func screenShortcutRejectsUnknownDuplicateAndEmptyIDs() {
    let known = NativeShortcut(id: "launcher", key: "Option+L", enabled: true)
    #expect(DesktopIntegration.merged([known, .init(id: "unknown", key: "Option+T", enabled: true)]) == nil)
    #expect(DesktopIntegration.merged([known, known]) == nil)
    #expect(DesktopIntegration.merged([]) == nil)
}

@Test func screenShortcutDisablesInvalidBindings() throws {
    let stored = [NativeShortcut(id: "translateSelection", key: "Shift+T", enabled: true),
                  NativeShortcut(id: "launcher", key: "Control+L", enabled: true)]
    let merged = try #require(DesktopIntegration.merged(stored))
    #expect(merged.map(\.key) == ["Control+Option+Space", "Option+T", "Control+L", "Option+Shift+T"])
    #expect(merged.map(\.enabled) == [false, false, true, false])
}

@Test func screenTextRecognizesPNGData() throws {
    let context = try #require(CGContext(data: nil, width: 640, height: 160, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 640, height: 160))
    let text = NSAttributedString(string: "VIEZAN 2026", attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, 72, nil),
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1)])
    context.textPosition = CGPoint(x: 32, y: 52)
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    let png = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    #expect(try Attachments.recognize(png as Data).contains("VIEZAN"))
}

@Test func screenTextRejectsNonImageData() {
    #expect(throws: (any Error).self) { try Attachments.recognize(Data("not an image".utf8)) }
}

@Test @MainActor func updateSnoozeHidesTheVersionForADayAndVoiceRateStaysWithinBounds() {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now: Double = 5_000_000
    store.clock = { now }
    #expect(store.autoCheckUpdates)
    store.autoCheckUpdates = false
    #expect(!store.autoCheckUpdates)
    #expect(!store.updateSnoozed("9.9.9"))
    // No prompt means nothing to snooze; the preference stays untouched.
    store.snoozeUpdate()
    #expect(store.workspace.updates?.snoozedVersion == nil)
    store.setVoice(provider: "edge", voice: "", rate: 1.25)
    #expect(store.workspace.voice?.rate == 1.25)
    #expect(store.audio.voiceRate == 1.25)
    store.setVoice(provider: "system", voice: "")
    #expect(store.workspace.voice?.rate == 1.25)
    store.setVoice(provider: "system", voice: "", rate: 9)
    #expect(store.workspace.voice?.rate == 1.25)
    #expect(!VoicePreferences(provider: "openai", voice: "nova", rate: 0.1).valid)
    #expect(VoicePreferences(provider: "openai", voice: "nova", rate: 1.5).valid)
}

@Test func pastedImageBytesIngestLikeAFileAndRejectNonImages() throws {
    let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0, green: 0.5, blue: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    let png = NSMutableData()
    let destination = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil); #expect(CGImageDestinationFinalize(destination))
    let attachment = try Attachments.ingest(png as Data, name: "pasted-image.png")
    // Ingest writes into the real attachment store; leave nothing behind.
    defer { try? FileManager.default.removeItem(at: FilePersistence.previewURL().deletingLastPathComponent().appendingPathComponent("attachments").appendingPathComponent(attachment.id)) }
    #expect(attachment.mime == "image/png")
    #expect(attachment.name == "pasted-image.png")
    #expect(try Attachments.data(attachment).count == png.length)
    #expect(throws: (any Error).self) { try Attachments.ingest(Data("not an image".utf8), name: "x.png") }
    #expect(throws: (any Error).self) { try Attachments.ingest(Data(), name: "empty.png") }
}

@Test @MainActor func theLastWorkspaceModuleStaysOnAndSentenceComparisonIsRemembered() {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    #expect(store.lockedModule == nil)
    for module in WorkbenchStore.workspaceModules where module != "translate" { store.setModule(module, enabled: false) }
    #expect(store.lockedModule == "translate")
    store.setModule("translate", enabled: false)
    #expect(store.moduleEnabled("translate"))
    store.setModule("chat", enabled: true)
    #expect(store.lockedModule == nil)
    store.setModule("translate", enabled: false)
    #expect(!store.moduleEnabled("translate"))
    #expect(!store.compareBySentence)
    store.compareBySentence = true
    #expect(store.workspace.compareBySentence == true)
}

// History reads newest first, scoped to one feature or to all, and never lists sessions without work.
@Test @MainActor func historyOrdersByLatestChangeAcrossFeatures() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    // Edits land within one millisecond otherwise, and the order under test is by time of change.
    func later() { Thread.sleep(forTimeInterval: 0.003) }
    let first = store.session.id
    store.setDraft(first, "first chat"); later()
    store.newSession(); let second = store.session.id
    store.setDraft(second, "second chat"); later()
    store.navigate(.translate); store.setDraft(store.session.id, "a translation"); let translation = store.session.id; later()
    store.navigate(.chat)
    store.setDraft(first, "first chat, edited later"); later()
    store.setDraft(translation, "a translation, edited last")
    #expect(store.history(query: "").map(\.id) == [first, second])
    #expect(store.history(query: "", features: []).map(\.id) == [translation, first, second])
    #expect(store.history(query: "", features: [.translate]).map(\.id) == [translation])
    #expect(store.history(query: "translation", features: []).map(\.id) == [translation])
}

@Test @MainActor func newSessionSweepsEarlierEmptySessionsOfItsFeature() {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let kept = store.session.id
    store.setDraft(kept, "keep me")
    store.newSession(); store.newSession(); store.newSession()
    #expect(store.workspace.sessions.filter { $0.feature == .chat }.count == 2)
    #expect(store.workspace.sessions.contains { $0.id == kept })
    #expect(store.session.hasWork == false)
    // Other features' empty sessions are not this feature's business.
    #expect(store.workspace.sessions.contains { $0.feature == .translate })
}

@Test @MainActor func undoingASessionDeleteRestoresItsTasksAndComparisons() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.translate); let id = store.session.id
    store.setDraft(id, "Xin chào")
    let task = try #require(store.submit(id))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Hello", terminal: .failed)
    store.compare(id, models: ["demo.standard", "demo.slow"])
    for item in store.comparisons(id) { if let running = store.running(item.id) { store.cancel(running.id) } }
    let columns = store.comparisons(id).map(\.id), tasks = store.workspace.tasks.map(\.id)
    #expect(columns.count == 2)
    let removed = try store.removeSession(id)
    #expect(store.workspace.tasks.isEmpty && store.comparisons(id).isEmpty)
    store.restoreSession(removed.session, at: removed.index, comparisons: removed.comparisons, tasks: removed.tasks)
    #expect(store.comparisons(id).map(\.id) == columns)
    #expect(store.workspace.tasks.map(\.id) == tasks)
    _ = try store.workspace.validated()
}

@Test @MainActor func removingASessionIsUndoableAndKeepsAnActiveSession() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let id = store.session.id
    store.setDraft(id, "to delete")
    store.newSession(); let other = store.session.id; store.setDraft(other, "other")
    store.select(id)
    let removed = try store.removeSession(id)
    #expect(store.session(id) == nil)
    #expect(store.session.id == other)
    #expect(removed.session.draft == "to delete")
    store.restoreSession(removed.session, at: removed.index)
    #expect(store.session(id)?.draft == "to delete")
    #expect(store.session.id == id)
    // Deleting the last session of a feature leaves a fresh one to type into.
    try store.removeSession(id); try store.removeSession(other)
    #expect(store.session.feature == .chat && !store.session.hasWork)
}

@Test func importedTitlesReadThroughMacRomanAreRepaired() {
    let damaged = String(data: "Giải thích ngắn gọn".data(using: .utf8)!, encoding: .macOSRoman)!
    #expect(TextRepair.looksDamaged(damaged))
    #expect(TextRepair.repaired(damaged) == "Giải thích ngắn gọn")
    #expect(TextRepair.repaired("Giải thích ngắn gọn") == "Giải thích ngắn gọn")
    #expect(TextRepair.repaired("√2 ≈ 1,41") == "√2 ≈ 1,41")
    #expect(TextRepair.looksDamaged("plain title") == false)
}

@Test func derivedTitlesPreferTheImageOverADroppedPath() {
    let image = ImageAttachment(id: "a", name: "screenshot.png", mime: "image/png")
    #expect(Session.derivedTitle(draft: "file:///private/tmp/x/screenshot.png", images: [image]) == "screenshot.png")
    #expect(Session.derivedTitle(draft: "", images: [image]) == "screenshot.png")
    #expect(Session.derivedTitle(draft: "file:///Users/me/B%C3%A1o%20c%C3%A1o.png", images: nil) == "Báo cáo.png")
    #expect(Session.derivedTitle(draft: "Hello\nworld", images: [image]) == "Hello world")
    #expect(Session.derivedTitle(draft: String(repeating: "x", count: 100), images: nil).count == 64)
}

@Test func historyBucketsFollowTheCalendar() {
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "Asia/Ho_Chi_Minh")!
    let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 15))!
    func at(daysAgo: Int, hour: Int = 9) -> Double { calendar.date(byAdding: .day, value: -daysAgo, to: calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now)!)!.timeIntervalSince1970 }
    #expect(HistoryBucket.of(at(daysAgo: 0, hour: 1), now: now, calendar: calendar) == .today)
    #expect(HistoryBucket.of(at(daysAgo: 1, hour: 23), now: now, calendar: calendar) == .yesterday)
    #expect(HistoryBucket.of(at(daysAgo: 5), now: now, calendar: calendar) == .week)
    #expect(HistoryBucket.of(at(daysAgo: 9), now: now, calendar: calendar) == .older)
    #expect(HistoryBucket.of(nil, now: now, calendar: calendar) == .older)
}

// MARK: - Liquid Glass 2.0 backend (BACKEND-GAPS #1, #2, #5, #9, #21)

@Test @MainActor func dictionaryKeepsOverlongContextUntilItCanBeSubmitted() throws {
    let persistence = MemoryPersistence()
    let store = WorkbenchStore(persistence: persistence, automaticProvider: false)
    store.navigate(.dictionary)
    let id = store.session.id
    store.setDraft(id, "bank")
    store.setModel(id, "demo.standard")
    let limit = String(repeating: "👩🏽‍💻", count: 500)
    let over = limit + "ề"
    store.setDictionaryContext(id, over)
    #expect(store.session(id)?.dictionaryContext == over)
    #expect(store.submit(id) == nil)
    #expect(store.workspace.tasks.isEmpty)

    let reopened = WorkbenchStore(persistence: persistence, automaticProvider: false)
    #expect(reopened.session(id)?.dictionaryContext == over)
    #expect(reopened.submit(id) == nil)
    reopened.setDictionaryContext(id, limit)
    let lookup = try #require(reopened.submit(id))
    #expect(lookup.request.dictionaryContext == limit)
    reopened.cancel(lookup.id)
    let cancelled = try #require(reopened.workspace.tasks.first)
    #expect(reopened.canRetry(cancelled))
    var overlongRequest = cancelled
    overlongRequest.request.dictionaryContext = over
    #expect(!reopened.canRetry(overlongRequest))
}

@Test @MainActor func unchangedDictionaryContextKeepsTheEntry() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.dictionary)
    let id = store.session.id
    store.setDraft(id, "serendipity"); store.setModel(id, "demo.standard")
    let task = try #require(store.submit(id))
    let json = #"{"headword":"serendipity","pronunciation":"/x/","meaning":"chance","translations":[{"text":"tình cờ","pronunciation":"tình cờ"}]}"#
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: json, terminal: .succeeded)
    let revision = try #require(store.session(id)).revision
    // A field echoing its own value (focus, a session switch) must not clear the entry.
    store.setDictionaryContext(id, "")
    #expect(store.session(id)?.output == json)
    #expect(store.session(id)?.revision == revision)
    // A real change still invalidates the entry, as before.
    store.setDictionaryContext(id, "science")
    #expect(store.session(id)?.output == "")
    #expect(store.session(id)?.revision == revision + 1)
}

@Test @MainActor func tasksRecordWhenEachAttemptStartedAndEnded() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now = 1_000.0; store.clock = { now }
    let id = store.session.id
    store.setDraft(id, "Hello"); store.setModel(id, "demo.slow")
    let task = try #require(store.submit(id))
    #expect(store.workspace.tasks.first?.started == 1_000)
    #expect(store.workspace.tasks.first?.duration == nil) // still running
    now = 1_001.4
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Hi", terminal: .succeeded)
    let finished = try #require(store.workspace.tasks.first)
    #expect(finished.finished == 1_001.4)
    #expect(abs((finished.duration ?? 0) - 1.4) < 0.0001)
}

@Test func tasksFromOlderSnapshotsDecodeWithoutTimes() throws {
    let request = Request(sessionID: "s", feature: .chat, model: "demo.standard", input: "Hi", source: "auto", target: "vi", revision: 1, locale: "vi")
    var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(WorkTask(id: "t", attemptID: "a", request: request, status: .succeeded, output: "ok"))) as? [String: Any])
    saved.removeValue(forKey: "started"); saved.removeValue(forKey: "finished")
    let task = try JSONDecoder().decode(WorkTask.self, from: JSONSerialization.data(withJSONObject: saved))
    #expect(task.started == nil && task.finished == nil && task.duration == nil)
}

@Test func dictionaryEntriesCarryOptionalRelatedWords() {
    let base = #""headword":"serendipity","pronunciation":"/x/","meaning":"chance","translations":[{"text":"tình cờ","pronunciation":"tình cờ"}]"#
    let related = DictionaryEntry.parse("{" + base + #","related":{"derived":["serendipitous"],"synonyms":["luck","chance",""],"antonyms":[]}}"#)
    #expect(related?.related?.derived == ["serendipitous"])
    #expect(related?.related?.synonyms == ["luck", "chance"])
    #expect(related?.related?.antonyms == nil)
    #expect(related?.related?.count == 3)
    // Older entries have no related block; a malformed one is dropped, never failing the entry.
    #expect(DictionaryEntry.parse("{" + base + "}")?.related == nil)
    let malformed = DictionaryEntry.parse("{" + base + #","related":"luck, chance"}"#)
    #expect(malformed?.headword == "serendipity")
    #expect(malformed?.related == nil)
}

@Test func dictionaryPromptIsTheSharedContract() {
    let request = Request(sessionID: "s", feature: .dictionary, model: "demo.standard", input: "serendipity", source: "en", target: "vi", revision: 1, locale: "vi", dictionaryContext: "science")
    let system = DictionaryEntry.prompt(request)
    #expect(system.contains("\"vi\"") && system.contains("\"en\""))
    #expect(!system.contains("{{TARGET}}") && !system.contains("{{SOURCE}}"))
    #expect(system.contains("\"related\"") && system.contains("nuance") && system.contains("→"))
    #expect(DictionaryEntry.userMessage(request) == "Term: serendipity\nContext: science")
}

@Test func onlyProvidersThatHonourItGetASpeakingRate() {
    #expect(VoicePreferences.rateSupported("system"))
    #expect(VoicePreferences.rateSupported("edge"))
    #expect(VoicePreferences.rateSupported("openai"))
    #expect(!VoicePreferences.rateSupported("gemini"))
    #expect(!VoicePreferences.rateSupported("elevenlabs"))
}

// Overlays-Listen: the system voice's own "finished" event ends reading, whatever the
// synthesizer still reports; a late event from an earlier utterance does not end the next one.
@MainActor @Test func systemSpeechFinishEndsReading() {
    let audio = NativeAudio(), first = NSObject(), second = NSObject()
    audio.beginSystemSpeech(ObjectIdentifier(first))
    #expect(audio.speaking)
    audio.systemSpeechFinished(ObjectIdentifier(first))
    #expect(!audio.speaking)
    audio.beginSystemSpeech(ObjectIdentifier(second))
    audio.systemSpeechFinished(ObjectIdentifier(first))
    #expect(audio.speaking)
    audio.stopSpeaking()
    #expect(!audio.speaking)
    audio.systemSpeechFinished(ObjectIdentifier(second))
    #expect(!audio.speaking)
}

// MARK: - Liquid Glass 2.0 backend, second pass (BACKEND-GAPS #3 #4 #6 #7 #23 #30 #41 #52 #53 #56 #57 #64 #70)

@Test @MainActor func emptiedNameFallsBackToTheFirstQuestion() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let id = store.session.id
    store.setDraft(id, "1 dặm bằng bao nhiêu km?"); store.setModel(id, "demo.standard")
    let task = try #require(store.submit(id))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "1,609 km", terminal: .succeeded)
    store.renameSession(id, title: "Đổi đơn vị")
    #expect(store.session(id)?.title == "Đổi đơn vị")
    store.renameSession(id, title: "   ")
    #expect(store.session(id)?.title == "1 dặm bằng bao nhiêu km?")
    // A session with nothing asked yet still shows the default name.
    store.newSession(); let empty = store.session.id
    store.renameSession(empty, title: "")
    #expect(store.session(empty)?.title == "")
}

@Test @MainActor func archivingRecordsWhenAndTheArchiveSortsByIt() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    var now = 100.0; store.clock = { now }
    let first = store.session.id; store.setDraft(first, "first")
    store.newSession(); let second = store.session.id; store.setDraft(second, "second")
    now = 200; store.archiveSession(second, archived: true)
    now = 300; store.archiveSession(first, archived: true)
    #expect(store.session(first)?.archivedAt == 300 && store.session(first)?.updated == 300)
    #expect(store.history(query: "", archived: true).map(\.id) == [first, second])
    store.archiveSession(first, archived: false)
    #expect(store.session(first)?.archivedAt == nil)
    // Sessions archived before the field existed fall back to their last change.
    var legacy = Session(feature: .chat); legacy.archived = true; legacy.updated = 50
    #expect(WorkbenchStore.historyTime(legacy, archived: true) == 50)
    var saved = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as? [String: Any]); saved.removeValue(forKey: "archivedAt")
    #expect(try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: saved)).archivedAt == nil)
}

@Test @MainActor func archivingTheOnlyTranslationWithComparisonsOpensAFreshTurn() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.translate); let id = store.session.id
    store.setDraft(id, "Xin chào")
    store.compare(id, models: ["demo.standard", "demo.slow"])
    #expect(store.comparisons(id).count == 2)
    store.archiveSession(id, archived: true)
    #expect(store.session.id != id)
    #expect(store.session.comparisonParent == nil)
}

@Test @MainActor func comparisonKeepsTheCallersColumnOrder() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.translate); let id = store.session.id
    store.setDraft(id, "Xin chào")
    store.compare(id, models: ["demo.standard", "demo.failure", "demo.standard", "demo.slow"])
    #expect(store.comparisons(id).map(\.model) == ["demo.standard", "demo.failure", "demo.slow"])
}

@Test @MainActor func clearHistoryRemovesEveryEntryAndKeepsOneEmptySessionPerFeature() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let meetings: [InterpretationSession] = [InterpretationSession(model: "openai:gpt-4.1", provider: "openai", source: "en", target: "vi", locale: "vi")]
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONEncoder().encode(meetings).write(to: folder.appendingPathComponent("interpretation.json"))
    let interpretation = Interpretation(file: folder.appendingPathComponent("interpretation.json"))
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false, interpretation: interpretation)
    var quarantined = 0; store.quarantine = { _ in quarantined += 1 }
    let chat = store.session.id; store.setDraft(chat, "Hello"); store.setModel(chat, "demo.slow")
    let task = try #require(store.submit(chat))
    store.navigate(.dictionary); let word = store.session.id; store.setDraft(word, "luck"); store.toggleFavorite(word)
    #expect(store.clearableHistoryCount == 3)
    // Never while something runs.
    #expect(throws: StorageFailure.self) { try store.clearHistory() }
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: "Hi", terminal: .succeeded)
    try store.clearHistory()
    #expect(store.workspace.sessions.count == 3 && store.workspace.tasks.isEmpty)
    #expect(store.workspace.sessions.allSatisfy { !$0.hasWork })
    #expect(store.session(store.workspace.active["chat"]!)?.model == "demo.slow")
    #expect(interpretation.sessions.isEmpty && quarantined == 1 && store.clearableHistoryCount == 0)
}

@Test func dictionaryEntriesCarryOptionalContextSenseAndRegisters() {
    let translations = #"[{"text":"tình cờ","pronunciation":"x","examples":["a → b","c → d"],"exampleRegisters":["đời thường"]},{"text":"may","pronunciation":"y"}]"#
    let entry = DictionaryEntry.parse(#"{"headword":"serendipity","pronunciation":"/x/","meaning":"m","contextSense":1,"translations":"# + translations + "}")
    #expect(entry?.contextSense == 1)
    #expect(entry?.translations[0].register(0) == "đời thường")
    #expect(entry?.translations[0].register(1) == nil)
    // Older entries have neither; a wrong type or an out-of-range sense is dropped, never failing the entry.
    let older = DictionaryEntry.parse(#"{"headword":"w","pronunciation":"p","meaning":"m","translations":[{"text":"t","pronunciation":"p"}]}"#)
    #expect(older?.contextSense == nil && older?.translations[0].exampleRegisters == nil)
    let malformed = DictionaryEntry.parse(#"{"headword":"w","pronunciation":"p","meaning":"m","contextSense":9,"translations":[{"text":"t","pronunciation":"p","exampleRegisters":"formal"}]}"#)
    #expect(malformed?.headword == "w" && malformed?.contextSense == nil && malformed?.translations[0].exampleRegisters == nil)
    #expect(DictionaryEntry.prompt(Request(sessionID: "s", feature: .dictionary, model: "demo.standard", input: "x", source: "en", target: "vi", revision: 1, locale: "vi")).contains("notFound"))
}

@Test @MainActor func dictionaryNotFoundIsItsOwnOutcomeWithSuggestions() throws {
    let reply = #"{"notFound":true,"suggestions":[{"word":"serendipitous","partOfSpeech":"tính từ","meaning":"tình cờ may mắn"},"serendipity",{"word":""},1]}"#
    let missing = try #require(DictionaryEntry.notFound(reply))
    #expect(missing.suggestions.map(\.word) == ["serendipitous", "serendipity"])
    #expect(missing.suggestions.first?.meaning == "tình cờ may mắn")
    #expect(DictionaryEntry.notFound(#"{"headword":"x"}"#) == nil)
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.dictionary); let id = store.session.id
    store.setDraft(id, "serendipituos"); store.setModel(id, "demo.standard")
    let task = try #require(store.submit(id))
    store.receive(taskID: task.id, attemptID: task.attemptID, chunk: reply, terminal: .succeeded)
    #expect(store.workspace.tasks.first?.status == .failed && store.workspace.tasks.first?.errorCode == "dictionaryNotFound")
    #expect(store.session(id)?.output == reply)
}

@Test func imageDetailsAreOptionalAndBackupsMatchOnTheFile() throws {
    let old = try JSONDecoder().decode(ImageAttachment.self, from: Data(#"{"id":"a","name":"x.png","mime":"image/png"}"#.utf8))
    #expect(old.width == nil && old.height == nil && old.generator == nil)
    var sized = old; sized.width = 1024; sized.height = 1024; sized.generator = "openai:gpt-image-1"
    #expect(sized.sameFile(old) && sized != old)
    let encoded = try JSONDecoder().decode(ImageAttachment.self, from: JSONEncoder().encode(sized))
    #expect(encoded == sized)
}

@MainActor @Test func speakingRemembersItsSourceAndAOneOffProvider() {
    let audio = NativeAudio(); audio.voiceProvider = "system"
    // A cloud reading is preparing until audio plays; stopping first never reads a key.
    audio.speak("Xin chào", language: "vi", source: "result", provider: "openai")
    #expect(audio.speaking && audio.preparing && audio.speakingSource == "result" && audio.lastSource == "result")
    audio.stopSpeaking()
    #expect(!audio.speaking && !audio.preparing && audio.speakingSource == nil)
    #expect(audio.lastSource == "result" && audio.voiceProvider == "system")
}

// BACKEND-GAPS #18: Translate refuses a source over 5 000 characters before any provider call.
@Test @MainActor func translateRefusesASourceOverTheLimit() {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    store.navigate(.translate); let id = store.session.id
    store.setModel(id, "demo.standard")
    store.setDraft(id, String(repeating: "a", count: WorkbenchStore.translateLimit + 1))
    #expect(store.submit(id) == nil)
    store.compare(id, models: ["demo.standard", "demo.slow"])
    #expect(store.comparisons(id).isEmpty)
    store.setDraft(id, String(repeating: "a", count: WorkbenchStore.translateLimit))
    #expect(store.submit(id) != nil)
}

// Each analysis tab asks for its own section; the summary must not repeat the other three.
@Test @MainActor func summaryPromptsAskForOneSectionEach() {
    let kinds = ["summary", "actionItems", "decisions", "speakerAnalysis"]
    let prompts = kinds.map { Interpretation.summaryPrompt(kind: $0, target: "vi") }
    #expect(Set(prompts).count == kinds.count)
    #expect(prompts.allSatisfy { $0.contains("language vi") && $0.contains("only") })
    #expect(prompts[0].contains("do not add sections for action items, decisions, speakers"))
    #expect(!prompts[1].contains("decisions") && !prompts[2].contains("action items"))
}

// BACKEND-GAPS #37: cancelling a summary that is not running changes nothing.
@Test @MainActor func cancellingNoSummaryIsANoOp() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let interpretation = Interpretation(file: folder.appendingPathComponent("interpretation.json"))
    interpretation.cancelSummary()
    #expect(!interpretation.summarizing && interpretation.error == nil)
}

// MARK: - Remaining gaps (BACKEND-GAPS #8 #10 #12 #15 #16 #32 #45 #47 #59 #63 #66 #68)

@Test func paletteQueriesReadSumsPrefixesAndQuestions() {
    #expect(PaletteQuery.parse("2+3*4") == .calculation("14"))
    #expect(PaletteQuery.parse("? what is a mile") == .ask("what is a mile"))
    #expect(PaletteQuery.parse("t xin chào") == .translate("xin chào"))
    #expect(PaletteQuery.parse("D serendipity") == .lookup("serendipity"))
    #expect(PaletteQuery.parse("settings") == nil && PaletteQuery.parse("t ") == nil && PaletteQuery.parse("   ") == nil)
}

@Test func launcherHomeOffersEnabledPagesAndAFreshQuickChat() {
    #expect(LauncherHome.pages(enabled: { $0 != "interpret" }).map(\.route) == ["translate", "dictionary", "chat", "settings"])
    #expect(LauncherHome.pages(enabled: { _ in false }).map(\.route) == ["settings"])
    var chat = Session(feature: .chat); chat.updated = 1_000
    #expect(LauncherHome.continuable(chat) == nil) // nothing asked yet
    chat.messages = [Message(id: "m", role: "user", text: "Hi")]
    #expect(LauncherHome.continuable(chat)?.id == chat.id)
    #expect(LauncherHome.fresh(chat, now: 1_000 + 1_799) && !LauncherHome.fresh(chat, now: 1_000 + 1_800))
    chat.archived = true
    #expect(LauncherHome.continuable(chat) == nil)
}

@Test func localModelSuggestionsComeFromTheSharedContract() {
    let suggestions = NativeResources.shared.localModelSuggestions
    #expect(suggestions.map(\.id) == ["qwen3:4b", "gemma3:4b", "llama3.2:3b", "qwen2.5:7b"])
    #expect(suggestions.allSatisfy { $0.bytes > 0 && !$0.name.isEmpty && $0.note.hasPrefix("suggestion_") })
}

@Test func downloadEstimatesWaitForAStableRate() {
    #expect(NativeUpdates.remaining(elapsed: 10, fraction: 0.5) == 10)
    #expect(NativeUpdates.remaining(elapsed: 0.5, fraction: 0.5) == nil)
    #expect(NativeUpdates.remaining(elapsed: 10, fraction: 0.01) == nil)
    #expect(NativeUpdates.remaining(elapsed: 10, fraction: 1) == nil)
    #expect(ThermalMonitor.calibrationSeconds(fans: 2) == 45 + 2 * 82)
}

@MainActor @Test func voicesFollowTheLanguageTheyRead() {
    let audio = NativeAudio()
    audio.voiceProvider = "edge"
    #expect(audio.voice(for: "en") == nil) // cloud voices are named by the provider
    audio.voiceProvider = "system"; audio.voiceID = ""
    if let english = audio.voice(for: "en") { #expect(english.language.lowercased().hasPrefix("en")) }
    // A chosen Japanese voice never reads English.
    if let japanese = audio.voices.first(where: { $0.language.hasPrefix("ja") }) {
        audio.voiceID = japanese.id
        #expect(audio.voice(for: "ja")?.id == japanese.id)
        #expect(audio.voice(for: "en")?.id != japanese.id)
    }
    #expect(audio.recordingStarted == nil)
    #expect(["granted", "denied", "undetermined"].contains(MicrophonePermission.status))
}

@MainActor @Test func interpretationExportsTranslationOnlyAndReloadsAfterAStorageFailure() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("interpretation.json")
    var session = InterpretationSession(model: "openai:gpt-5", provider: "openai", source: "en", target: "vi", locale: "vi")
    var segment = InterpretationSegment(start: 0, end: 2); segment.speaker = "A"; segment.original = "Hello"; segment.translated = "Xin chào"; segment.status = "done"
    session.segments = [segment]
    // #68: an unreadable store blocks writes; "Thử lại" reads it again once it is fixed.
    try Data("not json".utf8).write(to: file)
    let interpretation = Interpretation(file: file)
    #expect(interpretation.storageBlocked && interpretation.error == "interpretStorageError")
    try JSONEncoder().encode([session]).write(to: file)
    interpretation.reload()
    #expect(!interpretation.storageBlocked && interpretation.error == nil && interpretation.sessions.count == 1)
    // #66: "Chỉ bản dịch" keeps speakers and timings, drops the original lines.
    #expect(interpretation.export(srt: false, translatedOnly: true).hasPrefix("[A] Xin chào"))
    #expect(!interpretation.export(srt: true, translatedOnly: true).contains("Hello"))
    #expect(interpretation.export(srt: false).hasPrefix("[A] Hello\nXin chào"))
}

@Test @MainActor func settledChatContextIsReleased() throws {
    let store = WorkbenchStore(persistence: MemoryPersistence(), automaticProvider: false)
    let id = store.session.id
    store.setDraft(id, "One")
    let first = try #require(store.submit(id))
    store.receive(taskID: first.id, attemptID: first.attemptID, chunk: "First", terminal: .succeeded)
    // The newest answer keeps its frozen context: it can still be regenerated.
    #expect(store.workspace.tasks.first(where: { $0.id == first.id })?.request.messages?.count == 1)
    store.setDraft(id, "Two")
    let second = try #require(store.submit(id))
    #expect(store.workspace.tasks.first(where: { $0.id == first.id })?.request.messages?.isEmpty == true)
    #expect(store.workspace.tasks.first(where: { $0.id == second.id })?.request.messages?.count == 3)
}
