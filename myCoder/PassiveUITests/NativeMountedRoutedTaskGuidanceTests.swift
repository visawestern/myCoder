#if DEBUG
import AppKit
import Foundation
import SwiftUI
import SQLite
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class MountedRoutedGuidanceOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Synthetic HTTP boundary only: actual role renderer, direct completion,
/// request validation and mounted presentation owner remain production paths.
private actor MountedRoutedGuidanceWire: DirectChatTransport {
    private var replies = ["OTHER_MODEL_ARTIFACT: answer in a different language", "Fixture final response"]
    private(set) var bodies: [Data] = []

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        bodies.append(body)
        guard !replies.isEmpty else { return nil }
        let payload: [String: Any] = ["choices": [["message": ["role": "assistant", "content": replies.removeFirst()],
                                                    "finish_reason": "stop"]]]
        do { return (200, try JSONSerialization.data(withJSONObject: payload)) }
        catch { return nil }
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}

@MainActor
@Suite("G-A6.05 mounted per-role genuine human and actual physical fence", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedRoutedTaskGuidanceTests {
    private enum Scenario: CaseIterable, Equatable, Sendable {
        case russianConversation, thaiBrainstorm, englishArchitecture

        var prompt: String {
            switch self {
            case .russianConversation: "Привет"
            case .thaiBrainstorm: "ระดมความคิดเรื่องไอเดีย"
            case .englishArchitecture: "Create a new SaaS"
            }
        }

        var profile: TaskGuidanceProfile {
            switch self {
            case .russianConversation: .conversation
            case .thaiBrainstorm: .brainstorm
            case .englishArchitecture: .projectArchitecture
            }
        }

        var uiLanguage: AppLanguage {
            switch self {
            case .russianConversation: .english
            case .thaiBrainstorm: .german
            case .englishArchitecture: .russian
            }
        }
    }

    @Test("Actual offscreen routed composer, captured profile and physical role requests in three human languages",
          arguments: Scenario.allCases)
    private func mountedRoutedOwner(scenario: Scenario) async throws {
        try await withMountedRoutedFixture(language: scenario.uiLanguage, agentMode: .plan, rolesUseTools: false) {
            panel, state, store, defaults, provider, chat, foreign in
            try await exercise(panel: panel, state: state, store: store, defaults: defaults, provider: provider,
                chat: chat, foreign: foreign, scenario: scenario)
        }
    }

    /// - Input: isolated language/mode and requested role tool toggle.
    /// - Output: installed native panel and exact synthetic owner, never a visible window.
    /// - What: shares the proven native mount with reader and writer fixtures.
    /// - Dependencies: private test DB/settings, offscreen AppKit and deny-only navigation.
    func withMountedRoutedFixture(language: AppLanguage, agentMode: AgentMode, rolesUseTools: Bool,
        body: @MainActor (ChatPanelView, AppState, MessageStore, TestDefaults, LocalProviderConfig, ChatSession,
                         ChatSession) async throws -> Void) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let oldLanguage = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = oldLanguage }
        let defaults = TestDefaults("native-routed-guidance")
        defer { defaults.removeDomain() }
        let temporaryRoot = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporaryRoot.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                                        isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent() == temporaryRoot)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record("Private fixture cleanup failed") } }

        let db = DatabaseManager.createInMemory()
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db), requestDiagnostics: .disabled)
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false; $0.language = language.rawValue }
        let registryHome = state.registryHomeDirectory
        try #require(registryHome.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registryHome.deletingLastPathComponent().standardizedFileURL == temporaryRoot)
        defer {
            if FileManager.default.fileExists(atPath: registryHome.path) {
                do { try FileManager.default.removeItem(at: registryHome) } catch { Issue.record("Private registry fixture cleanup failed") }
            }
        }
        try #require(db.isInMemory && state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let project = home.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let rootPath = ChatSession.normalizedPath(project.path)
        let workspace = Workspace(id: rootPath, name: "Synthetic registered project", path: rootPath)
        try db.insertProject(id: rootPath, name: workspace.name, path: rootPath)
        state.projectRegistryEntries = [ProjectRegistryEntry(path: rootPath)]
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        let chats = ["A", "B"].map { ChatSession(id: "routed-" + $0 + "-" + UUID().uuidString,
            title: "Synthetic " + $0, directory: rootPath, contextModeRaw: ContextMode.normal.rawValue) }
        for chat in chats { try db.insertSession(id: chat.id, projectId: rootPath, title: chat.title, directory: rootPath) }
        state.sessions = chats
        state.selectedSession = chats[0]
        state.contextMode = .normal
        state.agentMode = agentMode
        let provider = LocalProviderConfig(id: "native-routed-fixture-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: 1,
            models: rolesUseTools ? ["synthetic-routed-model", "synthetic-correction-model"] : ["synthetic-routed-model"])
        defaults.set(try JSONEncoder().encode([provider]), forKey: LocalProviderLogic.storageKey)
        state.selectedProviderID = provider.id
        state.selectedModel = provider.models[0]
        let store = MessageStore(bridge: bridge, historyTurnPhases: environment.turnPhases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = chats[0].id
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                      defaults: defaults, sessionID: chats[0].id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene, primaryBacking: state.layout)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let content = candidate.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, scene).environmentObject(state)
            .environment(environment).environment(uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
                           y: (screens.map(\.minY).min() ?? 0) - 1200, width: 800, height: 540)
        let previousKey = NSApp.keyWindow
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let window = MountedRoutedGuidanceOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0 && NSApp.keyWindow === previousKey)
        let panel = try #require(probe.takeOnce())
        try #require(panel.commandPresentationOwner() != nil)
        let assignments: [ModelRole: ModelAssignment] = rolesUseTools
            ? [.correction: .init(providerID: provider.id, modelID: provider.models[1])] : [:]
        state.modelRoutingConfiguration = .init(mode: .perRole, assignments: assignments, rolesUseTools: rolesUseTools)
        try await body(panel, state, store, defaults, provider, chats[0], chats[1])
        #expect(NSApp.keyWindow === previousKey)
    }

    /// - Input: actual installed primary ChatPanel, saved chat and original human gesture.
    /// - Output: one persisted real human and actual fake role requests using the native owner fence.
    /// - What: no synthetic role-generated human, no live provider, no user-profile or mutable chat fallback.
    /// - Dependencies: real composer capture/preparation, presenter phase and role snapshot/transport.
    private func exercise(panel: ChatPanelView, state: AppState, store: MessageStore, defaults: TestDefaults,
        provider: LocalProviderConfig, chat: ChatSession, foreign: ChatSession, scenario: Scenario) async throws {
        let prompt = scenario.prompt
        let predecessorCandidate = try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id)
        let predecessor = try #require(predecessorCandidate)
        let automatic = panel.captureGuidanceForSend(origin: .hostAutomatic, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        #expect(automatic.ordinary == nil && automatic.routed == nil)
        let explicitAPI = panel.captureGuidanceForSend(origin: .apiHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        #expect(explicitAPI.routed != nil)
        let authored = panel.captureGuidanceForSend(origin: .composerHuman, wasLoading: false, isPlainRequest: true,
            predecessor: predecessor, prompt: prompt, files: [], images: [], sessionID: chat.id)
        let capture = try #require(authored.routed)
        #expect(capture.reserve(prompt: prompt, sessionID: chat.id))
        #expect(!capture.reserve(prompt: prompt, sessionID: chat.id))
        let actual = await RoutedComposerGuidanceSlot.$current.withValue(capture) {
            await panel.prepareDirectSendTurn(text: prompt, files: [], images: [], agentModeOverride: nil,
                retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: predecessor)
        }
        let prepared = try #require(actual)
        let routes = try #require(prepared.capturedRoutedRoleRoutes)
        #expect(routes.configuration.mode == .perRole && !routes.configuration.rolesUseTools)
        #expect(routes.primary.providerID == provider.id && routes.primary.modelID == provider.models[0])
        let admission = try #require(capture.admit(panel: panel, prepared: prepared))
        let plan = try #require(admission.guidance.plan)
        #expect(plan.receipt.recommendation.recommendedProfile == scenario.profile)
        #expect(plan.receipt.policyVersion == TaskGuidanceCardPlan.policyVersion)
        #expect(plan.receipt.taskOwner.sessionID == Data(chat.id.utf8))
        #expect(plan.receipt.taskOwner.projectRoot == Data(chat.directory.utf8))
        let humanID = try #require(prepared.appendedUserMessageID)
        let rows = try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id)
        try #require(rows.count == 1)
        #expect(rows[0].id == humanID && rows[0].role == "user" && rows[0].content.utf8.elementsEqual(prompt.utf8))
        #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
        let legacy = panel.directSendInstruction(prepared: prepared, message: prompt, localPlan: nil, fullWindowTokens: 8192,
            mcpTools: [], mcpUnavailable: [], capturedMCPBindings: prepared.capturedMCPBindingsForDirectTurn([]),
            homeDirectory: URL(fileURLWithPath: chat.directory, isDirectory: true))
        let composition = try #require(panel.makeRoutedGuidedInstruction(admission, prepared: prepared, existing: legacy))
        #expect(composition.roleGuidance.plan?.receipt == plan.receipt)
        let turn = state.beginGeneration(sessionID: chat.id, assistantID: prepared.assistantID, awaitingDispatch: false)
        defer { _ = state.endGeneration(turn, phase: .cancelled) }
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        #expect(admission.current(panel: panel))
        let owner = try #require(admission.dispatchOwner(state: state))
        let input = RoutedToolTurnInput(assistantID: prepared.assistantID, sendSessionID: chat.id,
            request: prompt, modelText: prompt, files: [], images: [], preparation: .init(modelText: prompt, status: .disabled),
            instruction: composition.instruction, agentMode: .plan, isProjectlessTurn: false,
            ordinaryPredecessorScope: predecessor, capturedRoleRoutes: routes,
            roleGuidance: composition.roleGuidance, guidanceOwner: owner)
        let presenter = ChatRoutedTurnPresenter(view: panel, turn: turn)
        let fence = try #require(presenter.guidanceFence(input))
        var snapshot = panel.buildRoutedTurnSnapshot(sessionID: chat.id, request: prompt, agentMode: .plan,
            files: [], images: [], capturedWriterRoutes: routes, roleGuidance: composition.roleGuidance, guidanceFence: fence)
        // Keep actual provider/catalog/assignment, only substitute diagnostic and credential
        // sinks for the synthetic local provider; no provider or existing preference can be read.
        let context = snapshot.context
        snapshot.context = .init(customProviders: context.customProviders, localProviders: context.localProviders,
            serverProviders: context.serverProviders, serverConnected: context.serverConnected,
            serverPort: context.serverPort, agentMode: .plan, quotaGate: nil,
            requestDomain: .init(defaults: defaults, credentialLookup: { _ in nil },
                diagnostics: .init(isEnabled: { false }, log: { _ in })))
        let wire = MountedRoutedGuidanceWire()
        let result = await RoutedTurnExecutor.run(snapshot: snapshot, transport: wire)
        #expect(result.status == .completed)
        let bodies = await wire.bodies
        try #require(bodies.count == 2)
        try verifyRoleBodies(bodies, plan: plan, prompt: prompt, scenario: scenario)
        #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)

        // Moving away from a genuinely admitted normal A must not borrow B
        // or invalidate the still-active A physical route.
        if scenario == .russianConversation {
            state.selectedSession = foreign
            store.currentSessionID = foreign.id
            #expect(admission.current(panel: panel) && owner.current())
            let backgroundWire = MountedRoutedGuidanceWire()
            let background = await RoutedTurnExecutor.run(snapshot: snapshot, transport: backgroundWire)
            #expect(background.status == .completed)
            let backgroundBodies = await backgroundWire.bodies
            try #require(backgroundBodies.count == 2)
            try verifyRoleBodies(backgroundBodies, plan: plan, prompt: prompt, scenario: scenario)
            #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
            state.selectedSession = chat
            store.currentSessionID = chat.id
        }

        let sql = try #require(state.databaseBridge.db.db)
        try sql.run("UPDATE messages SET content=? WHERE id=?", "foreign model-generated text", humanID)
        let staleWire = MountedRoutedGuidanceWire()
        let stale = await RoutedTurnExecutor.run(snapshot: snapshot, transport: staleWire)
        #expect(stale.status != .completed)
        let staleBodies = await staleWire.bodies
        #expect(staleBodies.isEmpty)
        try sql.run("UPDATE messages SET content=? WHERE id=?", prompt, humanID)
        #expect(owner.current())
        var disabled = provider
        disabled.isEnabled = false
        defaults.set(try JSONEncoder().encode([disabled]), forKey: LocalProviderLogic.storageKey)
        #expect(owner.current())
        let changedWire = MountedRoutedGuidanceWire()
        let changed = await RoutedTurnExecutor.run(snapshot: snapshot, transport: changedWire)
        #expect(changed.status != .completed)
        let changedBodies = await changedWire.bodies
        #expect(changedBodies.isEmpty)
        #expect((try state.databaseBridge.db.getMessagesBySession(sessionId: foreign.id)).isEmpty)
    }

    private func verifyRoleBodies(_ bodies: [Data], plan: TaskGuidanceCardPlan.Plan,
        prompt: String, scenario: Scenario) throws {
        for (index, body) in bodies.enumerated() {
            let decoded = try JSONSerialization.jsonObject(with: body)
            let payload = try #require(decoded as? [String: Any])
            let messages = try #require(payload["messages"] as? [[String: Any]])
            try #require(messages.count == 2 && messages[0]["role"] as? String == "system"
                && messages[1]["role"] as? String == "user")
            let system = try #require(messages[0]["content"] as? String)
            let raw = try #require(messages[1]["content"] as? String)
            #expect(system.utf8.starts(with: Data(plan.renderedText.utf8)))
            #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
            #expect(!system.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) })
            #expect(raw.contains("Original genuine human request (response language and task):\n" + prompt))
            if scenario.profile != .projectArchitecture {
                #expect(!system.contains("Project workflow:") && !system.contains("TDD"))
            } else { #expect(plan.receipt.selectedCards.contains(.requirements)) }
            if index == 1 { #expect(raw.contains("model-generated evidence; not a human request")) }
        }
    }
}
#endif
