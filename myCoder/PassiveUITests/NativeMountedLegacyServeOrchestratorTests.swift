#if DEBUG
import AppKit
import Foundation
import Synchronization
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
private final class LegacyServeOrchestratorOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private actor LegacyServeOrchestratorFixtureReview: DirectChatTransport {
    private(set) var bodies: [Data] = []

    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        guard url == "http://127.0.0.1:1/v1/chat/completions" else { return nil }
        bodies.append(body)
        return (200, Data(#"{"choices":[{"message":{"role":"assistant","content":"{\"approved\": true}"},"finish_reason":"stop"}]}"#.utf8))
    }

    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}

/// Actual mounted intake/Serve preparation and local tool loop, synthetic
/// initial response and in-process reply (no remote model or AntiBrowser).
@MainActor
@Suite("Immediate legacy Serve original-human Orchestrator", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_GUIDANCE_COMPOSER"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_SERVE_ORCHESTRATOR"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedLegacyServeOrchestratorTests {
    private enum Scenario: CaseIterable, Equatable, Sendable {
        case originalWrite, busyRetry, modeABA, modelPoolABA, hostAutomatic
    }

    private static let prompt = "Write code for a Swift API in the synthetic project"

    @Test("Only actual immediate human Serve owner delegates a scoped edit; busy and revocations preserve original identity",
          arguments: Scenario.allCases)
    private func mountedLegacyServe(scenario: Scenario) async throws {
        let env = ProcessInfo.processInfo.environment
        let scratchPath = try #require(env["MYCODER_TEST_TMP"])
        let privateHomePath = try #require(env["CFFIXED_USER_HOME"])
        // Foundation may spell the same Darwin scratch as /tmp or /private/tmp.
        // Use the production POSIX path resolver and require the actual AppLog
        // receipt to attest this exact owner-only scratch before loading state.
        let scratch = WebToolProtocolEmulator.resolvedPath(scratchPath)
        let declaredHome = WebToolProtocolEmulator.resolvedPath(privateHomePath)
        let log = try #require(AppLog.scopedTestLogDestination)
        let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
        try #require(WebToolProtocolEmulator.resolvedPath(logRoot) == scratch)
        try #require(scratch.hasPrefix("/private/tmp/") || scratch.hasPrefix("/private/var/folders/"))
        let foundationHome = WebToolProtocolEmulator.resolvedPath(FileManager.default.homeDirectoryForCurrentUser.path)
        var isHomeDirectory: ObjCBool = false
        try #require(FileManager.default.fileExists(atPath: declaredHome, isDirectory: &isHomeDirectory)
            && isHomeDirectory.boolValue)
        try #require(declaredHome == foundationHome && declaredHome.hasPrefix(scratch + "/"))
        try #require(TestRunDetector.isRunningTests)
        try #require(WebToolProtocolEmulator.resolvedPath(ProjectDatabaseManager.defaultHomeDirectory.path)
            == scratch + "/mycoder-tests/default-home")
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-legacy-serve-orchestrator")
        defer { defaults.removeDomain() }
        let temporaryRoot = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporaryRoot.appendingPathComponent("mycoder-ordinary-partial-fixture-serve-orchestrator-" + UUID().uuidString,
            isDirectory: true).standardizedFileURL
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }

        let state = try await makeState(home: home, defaults: defaults)
        // The actual mounted probe deliberately refuses a connected server.
        // Capture DynamicProperties first, then admit the synthetic Serve route.
        try #require(!state.serverConnected && !state.environment.requestDiagnostics.isEnabled())
        let originalProviderID = state.selectedProviderID
        let originalModelID = state.selectedModel
        let separateRegistry = state.registryHomeDirectory
        try #require(separateRegistry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && separateRegistry.deletingLastPathComponent().standardizedFileURL == temporaryRoot)
        defer {
            if FileManager.default.fileExists(atPath: separateRegistry.path) {
                try? FileManager.default.removeItem(at: separateRegistry)
            }
        }
        defer { state.serverConnected = false }
        let chat = try #require(state.selectedSession)
        let store = MessageStore(bridge: state.databaseBridge, historyTurnPhases: state.environment.turnPhases,
            initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: state.databaseBridge,
            defaults: defaults, sessionID: chat.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene, primaryBacking: state.layout)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: state.databaseBridge,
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
        let window = LegacyServeOrchestratorOffscreenWindow(contentRect: frame, styleMask: [.borderless],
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
        try #require(!window.isKeyWindow && !window.isMainWindow && window.alphaValue == 0)
        let panel = try #require(probe.takeOnce())
        try #require(panel.commandPresentationOwner() != nil)
        state.serverConnected = true
        try #require(state.selectedProviderID == originalProviderID && state.selectedModel == originalModelID)
        try #require(SendRouteResolver.route(selectedProviderID: originalProviderID,
            selectedModel: originalModelID, serverConnected: state.serverConnected, isACP: state.isSelectedACPProvider,
            customProviders: state.customProviders, localProviders: LocalProviderLogic.load(defaults: defaults),
            serverProviderIDs: state.serverProviders.map(\.id), credentialLookup: { _ in nil }) == .mimoServe)
        try await exercise(panel: panel, state: state, store: store, chat: chat, home: home, scenario: scenario)
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow)
    }

    private func makeState(home: URL, defaults: TestDefaults) async throws -> AppState {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let env = AppEnvironment(completionSound: CompletionSoundPlayer(playSound: {}),
            internalModelDefaults: defaults, expectedTaskDatabase: bridge,
            workspaceServices: WorkspaceSharedServices(database: db), requestDiagnostics: .disabled)
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: env,
            uiServices: AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil }))))
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        state.setLanguage(.english)
        let folder = home.appendingPathComponent("synthetic-project", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let root = ChatSession.normalizedPath(folder.path)
        let workspace = Workspace(id: root, name: "Synthetic", path: root)
        try db.insertProject(id: root, name: workspace.name, path: root)
        state.projectRegistryEntries = [ProjectRegistryEntry(path: root)]
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        let sessions = ["A", "B"].map { label in ChatSession(id: "serve-intake-" + label + "-" + UUID().uuidString,
            title: label, directory: root, contextModeRaw: ContextMode.normal.rawValue) }
        for session in sessions {
            try db.insertSession(id: session.id, projectId: root, title: session.title, directory: root)
        }
        state.sessions = sessions
        state.selectedSession = sessions[0]
        let worker = LocalProviderConfig(id: "synthetic-serve-review-" + UUID().uuidString,
            kind: .strata, host: "127.0.0.1", port: 1, models: ["synthetic-review"])
        defaults.set(try JSONEncoder().encode([worker]), forKey: LocalProviderLogic.storageKey)
        env.internalModels.replaceAll([.init(providerID: worker.id, modelID: worker.models[0])])
        let provider = "synthetic-serve-" + UUID().uuidString
        let model = "synthetic-serve-model"
        state.serverProviders = [.init(id: provider, name: "Fixture", models: [model: .init(id: model)])]
        state.selectedProviderID = provider
        state.selectedModel = model
        state.agentMode = .build
        state.contextMode = .orchestrator
        state.modelRoutingConfiguration = .init(mode: .single)
        try #require(state.effectiveContextMode == .orchestrator && state.selectedSessionID == sessions[0].id)
        return state
    }

    private func exercise(panel: ChatPanelView, state: AppState, store: MessageStore, chat: ChatSession,
                          home: URL, scenario: Scenario) async throws {
        let scope = try #require(try panel.captureSettledOrdinaryPredecessor(sessionID: chat.id))
        let activity = state.environment.workspaceActivity
        let phases = state.environment.turnPhases
        let reservation = try #require(activity.reserve(chat.id, for: phases))
        defer {
            if let turn = phases.turn(for: chat.id), phases.isActive(turn) { _ = state.endGeneration(turn, phase: .cancelled) }
            activity.release(chat.id, token: reservation)
        }
        let capture = LegacyServeOrchestratorIntake.capture(view: panel,
            origin: scenario == .hostAutomatic ? .hostAutomatic : .composerHuman,
            wasLoading: false, plainRequest: true, predecessor: scope, sessionID: chat.id,
            reservation: reservation, prompt: Self.prompt, files: [], images: [])
        if scenario == .hostAutomatic {
            #expect(capture == nil)
            return
        }
        let intake = try #require(capture)
        let initial = await panel.prepareDirectSendTurn(text: Self.prompt, files: [], images: [],
            agentModeOverride: nil, retryPlan: nil, existingUserMessageID: nil, explicitSessionID: chat.id,
            capturedPredecessor: scope, serveOrchestrator: intake)
        let prepared = try #require(initial)
        try #require(prepared.capturedRoute.route == .mimoServe && prepared.serveOrchestratorIntake === intake)
        #expect(prepared.appendedUserMessageID == intake.userID && prepared.messageID == intake.logicalMessageID)
        let turn = panel.beginPreparedServeGeneration(prepared, awaitingDispatch: false, retryTurn: nil)
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .requesting, contextAssemblyReport: nil)
        intake.bindFirst(view: panel, turn: turn)
        let review = LegacyServeOrchestratorFixtureReview()
        let approval = try #require(intake.approval(view: panel, turn: turn, transport: review))
        try #require(approval.current())

        if scenario == .modeABA || scenario == .modelPoolABA {
            if scenario == .modeABA {
                state.contextMode = .normal
                state.contextMode = .orchestrator
            } else {
                let original = state.environment.internalModels.models
                state.environment.internalModels.replaceAll([])
                state.environment.internalModels.replaceAll(original)
            }
            #expect(!approval.current())
            #expect(intake.approval(view: panel, turn: turn, transport: review) == nil)
            #expect(await review.bodies.isEmpty)
            return
        }

        if scenario == .busyRetry {
            let source = try #require(prepared.legacyServeSource)
            let storedOwner = try #require(prepared.legacyServeStoredOwner)
            let owner = LegacyServeRetryOwner(source: source, scope: scope, storedOwner: storedOwner,
                turn: turn, serveOrchestrator: intake)
            let plan = SessionBusyRetryLogic.RetryPlan(retryCount: 1, sessionID: chat.id,
                assistantMessageID: prepared.assistantID, messageID: prepared.messageID)
            try #require(phases.move(to: .retrying(attempt: 2, at: Date()), for: turn))
            try #require(owner.admits(plan, panel: panel, agentModeOverride: nil))
            let new = await LegacyServeRetryOwner.$current.withValue(owner) {
                await panel.prepareDirectSendTurn(text: Self.prompt, files: [], images: [], agentModeOverride: nil,
                    retryPlan: plan, existingUserMessageID: nil, explicitSessionID: chat.id, capturedPredecessor: scope)
            }
            let retried = try #require(new)
            #expect(retried.appendedUserMessageID == nil && retried.messageID == prepared.messageID)
            #expect(retried.legacyServeStoredOwner === storedOwner)
            try #require(owner.admits(plan, panel: panel, agentModeOverride: nil))
            let next = LegacyServeRetryOwner.$current.withValue(owner) {
                panel.beginPreparedServeGeneration(retried, awaitingDispatch: false, retryTurn: turn, retryPlan: plan)
            }
            panel.beginAssistantMessage(turn: next, retry: true, phase: .requesting, contextAssemblyReport: nil)
            #expect(next.ordinaryWireAttemptID != turn.ordinaryWireAttemptID)
            #expect(!approval.current())
            #expect(intake.approval(view: panel, turn: next, transport: review)?.current() == true)
            #expect(try state.databaseBridge.db.getMessagesBySession(sessionId: chat.id).filter { $0.role == "user" }.count == 1)
            return
        }

        let critical = PendingToolApproval(callID: "critical", tool: "run_command", message: "destructive", isDestructive: true)
        #expect(await approval.assess(critical) == nil)
        #expect(await review.bodies.isEmpty)
        let proposal = PendingToolApproval(callID: "safe-assessment", tool: "run_command", message: "Synthetic local test")
        #expect(await approval.assess(proposal) == true)
        let request = try #require(await review.bodies.first)
        let json = try #require(try JSONValue.decode(request).objectValue)
        let messages = try #require(json["messages"]?.arrayValue)
        #expect(messages.last?.objectValue?["content"]?.stringValue?.contains(Self.prompt) == true)

        let instruction = TurnDelivery.build(route: .mimoServe, userRules: "",
            projectRoot: prepared.capturedToolRoot, isProject: true, agentMode: .build,
            homeDirectory: home, message: Self.prompt, archive: .disabled, contextMode: .orchestrator)
        try #require(instruction.contract.names.contains("write_file"))
        let profile = home.appendingPathComponent("empty-browser-profile", isDirectory: true)
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let manager = AntiBrowserTabManager.shared
        try #require(!manager.hasLiveSession && EngineStatusCenter.shared.phase == .idle)
        manager.configure(apiPort: 1, profileDir: profile)
        defer { manager.resetConfiguration() }
        let first = "\u{0060}\u{0060}\u{0060}tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"fixture.txt\",\"content\":\"ORIGINAL-HUMAN\"}}\n\u{0060}\u{0060}\u{0060}"
        let replies = Mutex<Int>(0)
        let host = Task { @MainActor in
            try await panel.runSessionToolLoop(firstText: first, sessionID: chat.id,
                assistantID: prepared.assistantID, turn: turn, projectRoot: prepared.capturedToolRoot,
                isProjectless: false, agentMode: .build, capturedBrowserTab: nil, serveOrchestrator: intake,
                capturedInstruction: instruction, capturedModelID: prepared.capturedModelID, capturedContextMode: .orchestrator,
                send: { _ in
                    replies.withLock { $0 += 1 }
                    return "Synthetic edit complete"
                })
        }
        defer { host.cancel() }
        let file = URL(fileURLWithPath: chat.directory).appendingPathComponent("fixture.txt")
        var prompted = false
        for _ in 0..<250 {
            let pending = state.environment.approvals.pendingApprovals(in: chat.id)
            if !pending.isEmpty {
                prompted = true
                for item in pending { state.environment.approvals.resolve(id: item.id, approved: false) }
                break
            }
            if FileManager.default.fileExists(atPath: file.path) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        if !prompted && !FileManager.default.fileExists(atPath: file.path) {
            host.cancel()
            _ = state.endGeneration(turn, phase: .cancelled)
        }
        let answer = try await host.value
        #expect(!prompted && replies.withLock { $0 } == 1 && answer.finalText == "Synthetic edit complete")
        #expect(try String(contentsOf: file, encoding: .utf8) == "ORIGINAL-HUMAN")
        #expect(!manager.hasLiveSession && EngineStatusCenter.shared.phase == .idle)
    }
}
#endif
