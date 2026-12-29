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

@MainActor
private final class TaskGuidanceComposerOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The actual installed composer and actual direct preparation, with no new
/// production hook. No provider, tool, assistant phase or final system prompt
/// is dispatched by this separate acceptance stage.
@MainActor
@Suite("Mounted initial composer guidance intake and exact saved authorship", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedTaskGuidanceComposerTests {
    private enum Mutation: Equatable, Sendable, CaseIterable {
        case none, returnedChat, model, agentMode
    }

    @Test("Real primary native scene observes exact saved standalone or project user on the actual preparation path",
          arguments: [false, true])
    func actualInitialSavedHuman(standalone: Bool) async throws {
        try await exercise(standalone: standalone, mutation: .none)
    }

    @Test("Native composer capture cannot revive after chat A→B→A, a different model or changed agent mode",
          arguments: [Mutation.returnedChat, .model, .agentMode])
    private func revisedSelection(mutation: Mutation) async throws {
        try await exercise(standalone: true, mutation: mutation)
    }

    /// - Input: actual mounted selected scope, fixed synthetic request and optional changed owner.
    /// - Output: exact saved capture and one real human row, or no stale advisory receipt.
    /// - What: use production capture, handoff and direct preparation, never performDirectSend.
    /// - Dependencies: existing mounted probe, ComposerTurnHandoff, bounded human SQL.
    private func exercise(standalone: Bool, mutation: Mutation) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let oldLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = oldLanguage }
        let defaults = TestDefaults("mounted-guidance-composer")
        defer { defaults.removeDomain() }
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = root.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                               isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent().standardizedFileURL == root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let state = try await makeState(standalone: standalone, home: home, defaults: defaults)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == root)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        let chat = try #require(state.selectedSession)
        let foreign = try #require(state.sessions.first(where: { $0.id != chat.id }))
        let bridge = state.databaseBridge
        let store = MessageStore(bridge: bridge, historyTurnPhases: state.environment.turnPhases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                        defaults: defaults, sessionID: chat.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene, primaryBacking: state.layout)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let content = candidate.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, scene).environmentObject(state)
            .environment(state.environment).environment(state.uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 800, height: 540)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = TaskGuidanceComposerOffscreenWindow(contentRect: frame, styleMask: [.borderless],
                                                         backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: content)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer {
            probe.clear()
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
        for _ in 0..<120 {
            if probe.isReady, visibility.livePresentationID != nil { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(visibility.isPrimaryBacked && visibility.livePresentationID != nil)
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0
            && NSApp.keyWindow === previousKey && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        let panel = try #require(probe.takeOnce(), "The installed primary composer must be mounted")
        try #require(panel.commandPresentationOwner() != nil)
        try await verifyPreparer(panel: panel, state: state, store: store, chat: chat, foreign: foreign,
                                 sessionVisit: visibility.livePresentationID, mutation: mutation)
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow && !state.serverConnected)
    }

    /// - Input: fixed private namespace and isolated defaults.
    /// - Output: actual saved project or actual reserved standalone selection and empty synthetic foreign chat.
    /// - What: use only local synthetic provider metadata and deny all network from the fixture's MiMo client.
    /// - Dependencies: AppState, local provider defaults, in-memory SQLite, actual project registry.
    private func makeState(standalone: Bool, home: URL, defaults: TestDefaults) async throws -> AppState {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db))
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let directory: String
        if standalone {
            let workspace = state.standaloneWorkspace
            try #require(workspace.id == ChatSession.standaloneProjectKey && workspace.path == workspace.id)
            state.selectedWorkspace = workspace
            directory = workspace.path
        } else {
            let project = home.appendingPathComponent("project", isDirectory: true)
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            let path = ChatSession.normalizedPath(project.path)
            let registered = ProjectRegistryEntry(path: path)
            try #require(registered.id.utf8.elementsEqual(path.utf8) && registered.path.utf8.elementsEqual(path.utf8))
            let workspace = Workspace(id: path, name: "Synthetic registered project", path: path)
            try db.insertProject(id: workspace.id, name: workspace.name, path: workspace.path)
            state.projectRegistryEntries = [registered]
            state.workspaces = [workspace]
            state.selectedWorkspace = workspace
            directory = path
        }
        let sessions = ["A", "B"].map { label in
            ChatSession(id: "guidance-" + label + "-" + UUID().uuidString, title: "Synthetic " + label,
                        directory: directory, contextModeRaw: ContextMode.normal.rawValue)
        }
        for session in sessions {
            try db.insertSession(id: session.id, projectId: directory, title: session.title, directory: directory)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let provider = LocalProviderConfig(id: "guidance-synthetic-local-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: 1, models: ["guidance-synthetic-first", "guidance-synthetic-second"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        state.agentMode = .plan
        state.contextMode = .normal
        try #require(state.modelRoutingConfiguration.mode == .single && state.effectiveContextMode == .normal
            && state.projectFileIndexWatcher == nil && state.localProviderIDs.contains(provider.id))
        return state
    }

    /// - Input: installed native view, exact saved chat A, empty B and optional mutation after capture.
    /// - Output: one actual persisted human, no assistant attempt and exact provisional receipt only if live.
    /// - What: execute the production capture, handoff and prepareDirectSendTurn but stop before real provider path.
    /// - Dependencies: current native ownership/read scope and actual serializer, no synthetic result injection.
    private func verifyPreparer(panel: ChatPanelView, state: AppState, store: MessageStore, chat: ChatSession,
                                foreign: ChatSession, sessionVisit: UUID?, mutation: Mutation) async throws {
        let prompt = "Brainstorm possibilities e\u{0301}"
        let predecessorCandidate = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorCandidate)
        let capture = try #require(panel.captureComposerTaskGuidance(predecessor: predecessor,
            prompt: prompt, files: [], images: []))
        #expect(capture.pending.scope.owner.sceneVisit == sessionVisit)
        #expect(capture.pending.scope.owner.sessionID == Data(chat.id.utf8))
        #expect(capture.pending.scope.owner.projectRoot == (chat.directory == ChatSession.standaloneProjectKey
            ? nil : Data(chat.directory.utf8)))
        #expect(capture.pending.scope.bridge == ObjectIdentifier(state.databaseBridge))
        #expect(panel.captureComposerTaskGuidance(predecessor: nil, prompt: prompt, files: [], images: []) == nil)
        #expect(panel.captureComposerTaskGuidance(predecessor: predecessor, prompt: "/fixture", files: [], images: []) == nil)
        #expect(panel.captureComposerTaskGuidance(predecessor: predecessor, prompt: prompt,
            files: [FileInfo(name: "fixture.txt", type: .unknown)], images: []) == nil)
        let originalVisit = capture.pending.scope.backendChatEpoch
        let handoff = ComposerTurnHandoff(text: prompt, files: [], images: [], sessionID: chat.id,
                                        includeGuide: nil, taskGuidance: capture)
        switch mutation {
        case .none: break
        case .returnedChat:
            state.selectedSession = foreign
            store.currentSessionID = foreign.id
            state.selectedSession = chat
            store.currentSessionID = chat.id
            #expect(state.workspaceSceneBackendVisit.chatOwnershipEpoch != originalVisit)
        case .model: state.selectedModel = "guidance-synthetic-second"
        case .agentMode: state.agentMode = .build
        }
        var actual: DirectSendPreparationResult?
        let delivered = await handoff.deliver { payload in
            actual = await panel.prepareDirectSendTurn(text: payload.text, files: payload.files, images: payload.images,
                agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil,
                explicitSessionID: payload.sessionID, capturedPredecessor: predecessor,
                composerGuidance: payload.taskGuidance)
        }
        #expect(delivered)
        let prepared = try #require(actual)
        let savedID = try #require(prepared.appendedUserMessageID)
        let bridge = state.databaseBridge
        let rows = try bridge.db.getMessagesBySession(sessionId: chat.id)
        try #require(rows.count == 1)
        #expect(rows[0].id == savedID && rows[0].role == "user" && !rows[0].isFinished)
        #expect(rows[0].content.utf8.elementsEqual(prompt.utf8))
        #expect(store.messages(in: chat.id).map(\.id) == [savedID])
        #expect((try bridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        #expect(!store.hasUnsavedHistoryChanges && state.environment.turnPhases.turn(for: chat.id) == nil)
        #expect(prepared.capturedRoute.primary?.baseURL == "http://127.0.0.1:1/v1")
        if mutation == .none {
            let receipt = try #require(prepared.composerGuidance)
            #expect(savedID == capture.userID && receipt.authored.pending == capture.pending)
            #expect(receipt.plan.receipt.taskOwner == capture.pending.scope.owner)
            #expect(receipt.plan.receipt.recommendation.recommendedProfile == .brainstorm)
            #expect(receipt.plan.receipt.selectedCards.isEmpty)
            let observed = try bridge.db.readTaskGuidanceLatestHuman(owner: predecessor.owner,
                expectedStorage: predecessor.storage, userID: savedID, rawAuthoredText: prompt)
            #expect(observed.record.metadata != nil && observed.parts.count == 1)
            #expect(TaskGuidanceOwnerReceipt.observePersistedHuman(capture.pending,
                scope: capture.pending.scope, observation: observed) == receipt.authored)
        } else {
            #expect(savedID != capture.userID && prepared.composerGuidance == nil)
        }
    }
}
#endif
