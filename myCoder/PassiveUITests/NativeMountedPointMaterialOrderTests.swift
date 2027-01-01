#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

/// Actual mounted composer preparation and previous-material owner read,
/// actual compiler + 8 workers + local DirectTurnService. Only the transport
/// and the explicit saved receipt attachment are synthetic test boundaries.
@MainActor
@Suite("Mounted Point and Orchestrator material order", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
         && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
         && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_POINT_MATERIAL_ORDER"] == "1"
         && AppLog.scopedTestLogDestination != nil))
struct NativeMountedPointMaterialOrderTests {
    private static let system = "Synthetic mounted point fixture system instruction."
    private static let alpha = "func fixtureAlpha() -> String { \"STABLE_ALPHA_FIXTURE\" }\n"
    private static let oldBeta = "func fixtureBeta() -> String { \"OLD_BETA_FIXTURE\" }\n"
    private static let newBeta = "func fixtureBeta() -> String { \"NEW_BETA_FIXTURE\" }\n"

    @MainActor private final class InvisibleWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private actor Recipient: ChatTransport {
        private(set) var requests: [[DirectChatMessage]] = []
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.append(request.messages)
            return AsyncThrowingStream {
                $0.yield(.text("ONLY_SYNTHETIC_ASSISTANT_REPLY"))
                $0.yield(.finish(reason: "stop"))
                $0.finish()
            }
        }
    }

    @Test("Two actual native preparation owners admit only current compiled material in stable saved order",
          arguments: [ContextMode.pointContext, ContextMode.orchestrator])
    func twoMountedRequests(mode: ContextMode) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-point-order")
        defer { defaults.removeDomain() }
        let oldLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = oldLanguage }
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporary.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                                     isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent().standardizedFileURL == temporary)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { remove(home) }
        let project = home.appendingPathComponent("SyntheticProject", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let root = ChatSession.normalizedPath(project.path)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        defer { db.disconnectForReset() }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db), requestDiagnostics: .disabled)
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == temporary)
        defer { remove(registry) }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let registration = ProjectRegistryEntry(path: root)
        try #require(registration.id.utf8.elementsEqual(root.utf8) && registration.path.utf8.elementsEqual(root.utf8))
        let workspace = Workspace(id: root, name: "Synthetic point workspace", path: root)
        try db.insertProject(id: root, name: workspace.name, path: root)
        let chat = ChatSession(id: UUID().uuidString, title: "Point order", directory: root, contextModeRaw: mode.rawValue)
        let foreign = ChatSession(id: UUID().uuidString, title: "Foreign", directory: root)
        for owner in [chat, foreign] { try db.insertSession(id: owner.id, projectId: root, title: owner.title, directory: root) }
        state.projectRegistryEntries = [registration]
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        state.sessions = [chat, foreign]
        state.selectedSession = chat
        let provider = LocalProviderConfig(id: "point-order-" + UUID().uuidString, kind: .strata,
            host: "127.0.0.1", port: 1, models: ["point-order-synthetic"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        state.agentMode = .plan
        let internalRef = InternalModelRef(providerID: provider.id, modelID: provider.models[0])
        environment.internalModels.replaceAll([internalRef])
        try #require(environment.internalModels.models == [internalRef])
        try #require(state.selectContextMode(mode))
        state.setLanguage(.english)
        try #require(state.effectiveContextMode == mode && state.modelRoutingConfiguration.mode == .single
            && state.localProviderIDs.contains(provider.id) && state.projectFileIndexWatcher == nil)
        let records = try evidence(project: project, beta: Self.oldBeta)
        ProjectFileIndexStore.save(projectPath: root, records: records, database: db)
        let generation = try #require(db.startupReadReceipt)
        let schemaBefore = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let store = MessageStore(bridge: bridge, historyTurnPhases: environment.turnPhases, initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        store.append(.init(id: "foreign-row", role: .assistant, content: "ONLY_FOREIGN_ASSISTANT", isFinished: true), to: foreign.id)
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge, defaults: defaults, sessionID: chat.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene, primaryBacking: state.layout)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: bridge, initial: state.workspaceSceneBackendSelection)
        let view = candidate.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, scene).environmentObject(state)
            .environment(environment).environment(state.uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 800, height: 540)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = InvisibleWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { probe.clear(); window.orderOut(nil); window.contentView = nil; window.close() }
        for _ in 0..<120 {
            if probe.isReady, visibility.livePresentationID != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(visibility.isPrimaryBacked && visibility.livePresentationID != nil)
        let panel = try #require(probe.takeOnce())
        try #require(panel.commandPresentationOwner() != nil && !window.isKeyWindow && NSApp.keyWindow === previousKey)
        let recipients = Recipient()
        let first = try await request(panel: panel, store: store, state: state, chat: chat, mode: mode,
            text: "Inspect Alpha.swift Beta.swift fixtureAlpha fixtureBeta FIRST_HUMAN_ONLY", home: home,
            previous: [], recipient: recipients)
        // The cold first capture provisions memory before taking the final cookie.
        let firstScope = try #require(db.localCommandStorageStamp(expectedGeneration: schemaBefore.generation))
        #expect(firstScope.schemaVersion >= schemaBefore.schemaVersion)
        let changed = try evidence(project: project, beta: Self.newBeta)
        ProjectFileIndexStore.save(projectPath: root, records: Array(changed.reversed()), database: db)
        let second = try await request(panel: panel, store: store, state: state, chat: chat, mode: mode,
            text: "Inspect Beta.swift Alpha.swift fixtureBeta fixtureAlpha SECOND_HUMAN_ONLY", home: home,
            previous: first.materials, recipient: recipients)
        let alpha = try #require(first.materials.first { $0.label == "Alpha.swift" })
        let retainedAlpha = try #require(second.materials.first { $0.key == alpha.key })
        #expect(retainedAlpha.status == .unchanged && retainedAlpha.fingerprint.utf8.elementsEqual(alpha.fingerprint.utf8))
        let retainedKeys = second.materials.filter { $0.status == .unchanged }.map(\.key)
        try #require(!retainedKeys.isEmpty)
        #expect(retainedKeys == first.materials.map(\.key).filter { retainedKeys.contains($0) })
        let sent = await recipients.requests
        try #require(sent.count == 2 && sent.allSatisfy { $0.map(\.role) == ["system", "user"] })
        let last = try #require(sent.last?.last?.content)
        #expect(last.utf8.elementsEqual(second.preparation.modelText.utf8))
        #expect(last.contains("STABLE_ALPHA_FIXTURE") && last.contains("NEW_BETA_FIXTURE") && !last.contains("OLD_BETA_FIXTURE"))
        #expect(last.hasSuffix("SECOND_HUMAN_ONLY") && !last.contains("FIRST_HUMAN_ONLY"))
        #expect(!last.contains("ONLY_SYNTHETIC_ASSISTANT_REPLY") && !last.contains("ONLY_FOREIGN_ASSISTANT"))
        #expect(db.localCommandStorageStamp(expectedGeneration: firstScope.generation) == firstScope)
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow && !state.serverConnected)
    }

    private func evidence(project: URL, beta: String) throws -> [FileIndexRecord] {
        try [("Alpha.swift", Self.alpha), ("Beta.swift", beta)].map { name, code in
            let url = project.appendingPathComponent(name)
            let bytes = Data(code.utf8)
            if !FileManager.default.fileExists(atPath: url.path) || name == "Beta.swift" { try bytes.write(to: url) }
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey])
            let mtime = try #require(values.contentModificationDate)
            return FileIndexRecord(path: name, hash: ProjectFileScanner.hash(of: bytes), size: bytes.count,
                                   lastModified: mtime.timeIntervalSince1970, language: "swift", searchableText: code)
        }
    }

    private func request(panel: ChatPanelView, store: MessageStore, state: AppState, chat: ChatSession,
                         mode: ContextMode, text: String, home: URL, previous: [PointRequestSnapshot.Material],
                         recipient: Recipient) async throws -> PointMaterialPreparation.Result {
        let scope = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
        let prepared = try #require(await panel.prepareDirectSendTurn(text: text, files: [], images: [],
            agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
            capturedPredecessor: scope))
        let stored = try #require(prepared.ordinaryPredecessorScope)
        try #require(prepared.collectionMode == mode && stored.owner == scope.owner && stored.storage == scope.storage
            && prepared.capturedRoute.primary?.baseURL == "http://127.0.0.1:1/v1")
        let id = try #require(prepared.appendedUserMessageID)
        let owner = try #require(prepared.collectionRecordingOwner)
        try #require(owner.materialPresentation != nil && panel.stillOwnsPointSelection(prepared))
        let database = state.databaseBridge.db
        let records = await ChatPanelView.recordsForPointContext(projectPath: chat.directory, database: database)
        let compiled = await SendContextPreparationLogic.prepareAsync(message: text, records: records,
            projectPath: chat.directory, isEnabled: true, priorTurns: prepared.priorTurnsForContext,
            isPlanMode: true, systemPrompt: Self.system, hasTaskInstructions: true,
            skillsDirectory: home.appendingPathComponent("NoSkills"),
            graphRead: .owned(database: database, scope: scope), language: .english)
        let prior = await panel.previousPointMaterials(prepared, rawAuthoredText: text)
        #expect(prior == previous)
        if !previous.isEmpty { try #require(!prior.isEmpty) }
        let ordered = await PointMaterialPreparation.prepare(compiled, previous: prior, workers: 8)
        try #require(ordered.preparation.onlyCurrentRequest && ordered.preparation.pack != nil)
        try #require(ordered.materials.contains { $0.label == "Alpha.swift" })
        // Mirror the narrow metadata attachment boundary, not the full UI send.
        // The actual owner, user row, DB and compiler are not fabricated.
        let when = Date()
        let snapshot = PointRequestSnapshot(requestID: prepared.messageID, userID: id, assistantID: prepared.assistantID,
            mode: mode, recordedAt: when, sessionID: chat.id, projectRoot: chat.directory, prompt: text,
            materials: ordered.materials, sources: [], omitted: 0)
        store.update(id: id, in: chat.id) { row in
            guard owner.identifies(row), panel.stillOwnsPointSelection(prepared) else { return }
            row.sendInfo?.pointRequest = snapshot
        }
        try #require(store.messages(in: chat.id).last?.sendInfo?.pointRequest == snapshot && !store.hasUnsavedHistoryChanges)
        let modelText = ordered.preparation.modelText
        let parts = MessagePartsBuilder.build(text: modelText, files: [], images: []).compactMap(\.openAICompatible)
        let messages = ChatHistoryBuilder.messages(systemPrompt: Self.system, priorTurns: [], userText: modelText, parts: parts)
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: chat.id, assistantID: prepared.assistantID)
        let result = try await DirectTurnService.run(messages: messages, model: "point-order-synthetic", transport: recipient,
            sessionID: chat.id, phases: phases, turn: turn) { _ in }
        try #require(result == .finalAnswer)
        store.append(.init(id: prepared.assistantID, role: .assistant, content: "ONLY_SYNTHETIC_ASSISTANT_REPLY", isFinished: true), to: chat.id)
        return ordered
    }

    private func remove(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { Issue.record("Could not remove the private mounted fixture: \(error)") }
    }
}
#endif
