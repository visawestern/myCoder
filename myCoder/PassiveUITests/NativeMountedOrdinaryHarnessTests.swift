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
private final class OrdinaryHarnessOffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted ordinary projectless prompt", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_NATIVE_LOCAL_COMPOSER_FIXTURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_NATIVE_ORDINARY_HARNESS"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeMountedOrdinaryHarnessTests {
    private enum Failure: Error { case unexpectedRequest }
    private actor Transport: ChatTransport {
        private var rounds: [[TransportEvent]]
        private var requests: [[String]] = []
        private var names: [[String]] = []
        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw Failure.unexpectedRequest }
            requests.append(request.messages.map { $0.role + ":" + $0.content })
            names.append(request.tools?.map(\.name) ?? [])
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
        func receipt() -> ([[String]], [[String]]) { (requests, names) }
    }
    private actor Record {
        var events = [TurnEvent]()
        func record(_ event: TurnEvent) { events.append(event) }
        func snapshot() -> [TurnEvent] { events }
    }
    private final class Presenter: TurnApprovalPresenter {
        var requested = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) { requested += approvals.count }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @Test("Mounted empty or prior projectless conversation keeps the model route; explicit read is available",
          arguments: [false, true])
    func mountedPromptAndExplicitRead(hasHistory: Bool) async throws {
        try await exercise(hasHistory: hasHistory, selectedProject: false)
    }

    @Test("Mounted ordinary selected synthetic project keeps the normal harness and performs one explicit read")
    func mountedSelectedProjectRead() async throws {
        try await exercise(hasHistory: false, selectedProject: true)
    }

    /// - Input: fixed empty/prior history choice and optional registered project branch.
    /// - Output: assertions on the actual mounted ordinary harness and local tool execution.
    /// - What: one offscreen synthetic owner and fake provider; no real user paths or external model.
    /// - Dependencies: MountedLocalComposerFixture, DirectTurnService and LocalTurnToolRuntime.
    private func exercise(hasHistory: Bool, selectedProject: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("mounted-ordinary-harness")
        defer { defaults.removeDomain() }
        let root = FileManager.default.temporaryDirectory.standardizedFileURL
        // The nonexistent paths cannot yet infer their directory hint.
        let home = root.appendingPathComponent("mycoder-local-composer-fixture-" + UUID().uuidString,
                                               isDirectory: true).standardizedFileURL
        let read = home.appendingPathComponent("explicit-read", isDirectory: true).standardizedFileURL
        try #require(read.deletingLastPathComponent().standardizedFileURL.path.utf8
            .elementsEqual(home.path.utf8))
        try #require(home.deletingLastPathComponent().standardizedFileURL == root)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: read, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let marker = "SYNTHETIC_EXPLICIT_READ"
        try Data().write(to: read.appendingPathComponent(marker))
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: db), requestDiagnostics: .disabled)
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == root)
        defer { if FileManager.default.fileExists(atPath: registry.path) { try? FileManager.default.removeItem(at: registry) } }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        try #require(state.selectedWorkspace == nil && state.customProviders.isEmpty
            && state.serverProviders.isEmpty && !state.serverConnected)
        let projectRoot = selectedProject ? ChatSession.normalizedPath(read.path) : nil
        if let projectRoot {
            let workspace = Workspace(id: projectRoot, name: "Synthetic ordinary owner", path: projectRoot)
            let registered = ProjectRegistryEntry(path: projectRoot)
            try #require(registered.id.utf8.elementsEqual(projectRoot.utf8)
                && registered.path.utf8.elementsEqual(projectRoot.utf8))
            try db.insertProject(id: workspace.id, name: workspace.name, path: workspace.path)
            state.projectRegistryEntries = [registered]
            state.workspaces = [workspace]
            state.selectedWorkspace = workspace
        }
        let chat = ChatSession(id: "ordinary-harness-" + UUID().uuidString,
            title: "Synthetic conversation", directory: projectRoot ?? "")
        try db.insertSession(id: chat.id, projectId: projectRoot ?? ChatSession.standaloneProjectKey,
            title: chat.title, directory: chat.directory)
        state.sessions = [chat]
        state.selectedSession = chat
        state.selectedProviderID = MountedOrdinaryHarnessFixture.providerID
        state.selectedModel = MountedOrdinaryHarnessFixture.modelID
        state.agentMode = .plan
        state.contextMode = .normal
        try #require(state.selectedSession?.id == chat.id && state.selectedSession?.directory == chat.directory
            && state.projectFileIndexWatcher == nil
            && state.selectedProviderID == MountedOrdinaryHarnessFixture.providerID
            && state.effectiveSelectedModel() == MountedOrdinaryHarnessFixture.modelID
            && state.agentMode == .plan && state.effectiveContextMode == .normal)
        let store = MessageStore(bridge: bridge, initialRenderAppearance: (.black, true))
        store.currentSessionID = chat.id
        if hasHistory {
            store.append(Message(id: "synthetic-human", role: .user, content: "Synthetic previous question", isFinished: true), to: chat.id)
            store.append(Message(id: "synthetic-answer", role: .assistant, content: "Synthetic previous answer", isFinished: true), to: chat.id)
        }
        let source = MountedOrdinaryHarnessFixture(namespace: home, explicitRead: read, sessionID: chat.id,
            hasHistory: hasHistory, selectedProject: selectedProject, continuationPrompt: "продолжай")
        let fixture = MountedLocalComposerFixture(state: state, bridge: bridge, defaults: defaults,
            sessionID: chat.id, scenario: .ordinaryHarness(source))
        var panel = ChatPanelView(messageStore: store) { _ in }
        panel.mountedLocalComposerFixture = fixture
        let scene = UUID()
        let visibility = WorkspacePanelVisibilityPresentation(ownerID: scene)
        let selection = WorkspaceSceneSelectionPresentation(ownerID: scene, bridge: bridge,
            initial: state.workspaceSceneBackendSelection)
        let view = panel.environment(visibility).environment(selection)
            .environment(\.passiveTextPoolOwnerID, scene).environmentObject(state)
            .environment(environment).environment(state.uiServices).defaultAppStorage(defaults)
            .background {
                WorkspacePanelVisibilityWindowAttachment(owner: visibility, selection: selection)
                    .frame(width: 0, height: 0).allowsHitTesting(false)
            }
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
            y: (screens.map(\.minY).min() ?? 0) - 1200, width: 880, height: 570)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previousKey = NSApp.keyWindow
        let window = OrdinaryHarnessOffscreenWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: view)
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { fixture.clear(); window.orderOut(nil); window.contentView = nil; window.close() }
        try #require(!window.canBecomeKey && !window.canBecomeMain && !window.isKeyWindow
            && !window.isMainWindow && window.alphaValue == 0 && NSApp.keyWindow === previousKey
            && NSScreen.screens.allSatisfy { !$0.frame.intersects(window.frame) })
        for _ in 0..<120 {
            if fixture.isReady { break }
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(visibility.livePresentationID != nil, "Synthetic native attachment was not installed")
        try #require(fixture.isReady, "Synthetic mounted ordinary fixture did not accept its exact owner/route")
        let receipt = try #require(fixture.runOrdinaryHarnessOnce())
        #expect(receipt.route == .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil,
                                                   model: MountedOrdinaryHarnessFixture.modelID))
        let expectedHistory = hasHistory ? ["Synthetic previous question", "Synthetic previous answer"] : []
        let expectedRoles = hasHistory ? ["system", "user", "assistant", "user"] : ["system", "user"]
        #expect(receipt.history.map(\.content) == expectedHistory)
        #expect(receipt.requests.count == (selectedProject ? 1 : 3))
        #expect(receipt.isProject == selectedProject)
        #expect(receipt.workingDirectory.utf8.elementsEqual((projectRoot ?? home.path).utf8))
        if !selectedProject {
            #expect(receipt.requests.prefix(2).map(\.prompt) == ["status", "продолжай"])
        }
        for (index, request) in receipt.requests.enumerated() {
            #expect(request.messages.map(\.role) == expectedRoles)
            #expect(request.messages.dropFirst().map(\.content) == expectedHistory + [request.prompt])
            #expect(request.instruction.text.contains("SYNTHETIC_OWNER_RULE"))
            if selectedProject {
                #expect(request.instruction.text.contains("cwd: " + receipt.workingDirectory))
                #expect(request.instruction.contract.names.contains("list_dir"))
            } else {
                #expect(!request.instruction.text.contains("Concrete example (list cwd):"))
                #expect(!request.instruction.text.contains("cwd: " + home.path))
                #expect(request.instruction.text.contains("Do not enumerate directories, run commands, or test access merely to start a conversation"))
            }
            let explicit = selectedProject || index == 2
            let rounds: [[TransportEvent]] = explicit ? [
                [.toolCall(NativeToolCall(id: "explicit", name: "list_dir",
                    arguments: NativeToolCall.jsonArguments(["path": projectRoot ?? read.path]))), .finish(reason: "tool_calls")],
                [.text("Read completed."), .finish(reason: "stop")]
            ] : [[.text("Which task do you mean?"), .finish(reason: "stop")]]
            let transport = Transport(rounds)
            let phases = TurnPhaseCenter()
            let turn = phases.begin(sessionID: chat.id, assistantID: "synthetic-" + String(index))
            let presenter = Presenter()
            let executor = ProjectWebToolExecutor(projectRoot: receipt.workingDirectory, sessionId: chat.id,
                accessLevel: .askBeforeChanges, isProjectless: !receipt.isProject, homeDirectory: home,
                services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: home)))
            let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
                assistantID: "synthetic-" + String(index), sessionID: chat.id, projectRoot: receipt.workingDirectory,
                agentMode: .plan, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
            let record = Record()
            let completion = try await DirectTurnService.run(messages: request.messages,
                model: MountedOrdinaryHarnessFixture.modelID, nativeTools: request.instruction.contract.nativeTools(supported: true),
                transport: transport, tools: runtime, sessionID: chat.id, phases: phases, turn: turn) { await record.record($0) }
            let events = await record.snapshot()
            let (histories, names) = await transport.receipt()
            #expect(completion == .finalAnswer && presenter.requested == 0)
            #expect(histories.first == request.messages.map { $0.role + ":" + $0.content })
            #expect(names.first == request.instruction.contract.names)
            if explicit {
                #expect(histories.count == 2)
                #expect(events.filter { $0 == .toolFinished(tool: "list_dir", callID: "explicit", result: marker) }.count == 1)
                #expect(events.filter {
                    if case .toolStarted = $0 { return true }
                    return false
                }.count == 1)
                #expect(histories.last?.contains("tool:" + marker) == true)
            } else {
                #expect(histories.count == 1)
                #expect(events.contains(.text("Which task do you mean?")))
                #expect(!events.contains { event in
                    switch event { case .toolStarted, .toolFinished: return true; default: return false }
                })
            }
        }
        #expect(store.messages(in: chat.id).map(\.id) == (hasHistory ? ["synthetic-human", "synthetic-answer"] : []))
        #expect((try db.getMessagesBySession(sessionId: chat.id)).count == (hasHistory ? 2 : 0))
        #expect(NSApp.keyWindow === previousKey && !window.isKeyWindow && !state.serverConnected)
    }
}
#endif
