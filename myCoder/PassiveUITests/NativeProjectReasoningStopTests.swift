#if DEBUG
import AppKit
import Foundation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Mounted project Stop before any provider text", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1"
          && ProcessInfo.processInfo.environment["MYCODER_QA_NATIVE_PROJECT_REASONING_STOP"] == "1"
          && AppLog.scopedTestLogDestination != nil))
struct NativeProjectReasoningStopTests {
    private static let marker = "SYNTHETIC-REASONING-STOP-253"
    private static let original = "SYNTHETIC-ORIGINAL-253: identify the fixture file."
    private static let continuation = "продолжить"
    private static let foreign = "SYNTHETIC-FOREIGN-253"

    @MainActor private final class InvisibleWindow: NSWindow {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private actor Capture: ChatTransport {
        private(set) var planner: [[DirectChatMessage]] = []
        private(set) var primary: [[DirectChatMessage]] = []

        func plan(_ request: [DirectChatMessage]) -> String {
            planner.append(request)
            return #"{"files":[]}"#
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            primary.append(request.messages)
            return AsyncThrowingStream {
                $0.yield(.text("Synthetic reply after Stop."))
                $0.yield(.finish(reason: "stop"))
                $0.finish()
            }
        }
    }

    @Test("Reasoning-only Stop survives the actual file reopen and reaches both recipients",
          arguments: [ContextMode.pointContext, .orchestrator])
    func stoppedReasoningIsNotVisibleAnswer(mode: ContextMode) async throws {
        try await exercise(mode: mode, genuineWaitingLookalike: false)
    }

    @Test("Actual model prose equal to the host waiting line remains the visible draft")
    func realWaitingLookalikeIsNotErased() async throws {
        try await exercise(mode: .orchestrator, genuineWaitingLookalike: true)
    }

    /// - Input: explicit continuation mode and whether the provider wrote a waiting-text lookalike.
    /// - Output: actual native Stop row, fresh SQLite connection and captured synthetic requests.
    /// - What: no foreground window, real provider, shared storage or tools.
    /// - Dependencies: mounted reducer, exact Stop admission, bounded project history.
    private func exercise(mode: ContextMode, genuineWaitingLookalike: Bool) async throws {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("native-project-reasoning-stop")
        defer { defaults.removeDomain() }
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        let home = temporary.appendingPathComponent("mycoder-ordinary-partial-fixture-" + UUID().uuidString,
                                                     isDirectory: true).standardizedFileURL
        try #require(home.deletingLastPathComponent().standardizedFileURL == temporary)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { remove(home) }
        let project = home.appendingPathComponent("SyntheticProject", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        let file = home.appendingPathComponent("reasoning-stop.sqlite")
        let database = DatabaseManager(preparingAt: file)
        defer { database.disconnectForReset() }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: home)
        let environment = AppEnvironment(internalModelDefaults: defaults, expectedTaskDatabase: bridge,
                                         workspaceServices: WorkspaceSharedServices(database: database), requestDiagnostics: .disabled)
        let uiServices = AppUIServices(ceo: CEOModeController(ports: .init(restore: { nil })))
        let state = AppState(defaults: defaults, databaseBridge: bridge, environment: environment, uiServices: uiServices)
        let registry = state.registryHomeDirectory
        try #require(registry.lastPathComponent.hasPrefix("mycoder-test-home-")
            && registry.deletingLastPathComponent().standardizedFileURL == temporary)
        defer { remove(registry) }
        try await OrdinaryNavigationTestIsolation.installVerifiedTransport(on: state)
        state.updateSettings { $0.indexRepositories = false; $0.indexNewFolders = false }
        try #require(state.customProviders.isEmpty && state.serverProviders.isEmpty && !state.serverConnected)
        let root = ChatSession.normalizedPath(project.path)
        try database.insertProject(id: root, name: "Synthetic project", path: root)
        let owner = ChatSession(id: "reasoning-stop-owner", title: "Synthetic owner", directory: root,
                                contextModeRaw: mode.rawValue)
        let sibling = ChatSession(id: "reasoning-stop-sibling", title: "Synthetic sibling", directory: root)
        for session in [owner, sibling] {
            try database.insertSession(id: session.id, projectId: root, title: session.title, directory: root)
        }
        state.sessions = [owner, sibling]
        state.selectedSession = owner
        state.contextMode = mode
        let store = MessageStore(bridge: bridge, historyTurnPhases: environment.turnPhases,
                                 initialRenderAppearance: (.black, true))
        store.currentSessionID = owner.id
        store.append(.init(id: "original-human", role: .user, content: Self.original, isFinished: true), to: owner.id)
        store.append(.init(id: "foreign-reply", role: .assistant, content: Self.foreign, isFinished: true), to: sibling.id)
        let waiting = SendStatusText.waitingForResponse(modelID: "Synthetic", providerName: nil)
        try await mountAndStop(state: state, bridge: bridge, store: store, defaults: defaults,
                               owner: owner, waiting: waiting, genuineWaitingLookalike: genuineWaitingLookalike)
        try #require(store.messages(in: sibling.id).map(\.content) == [Self.foreign])
        database.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: file)
        defer { reopened.disconnectForReset() }
        try await verifyResumed(reopened: reopened, home: home, session: owner, mode: mode,
                                expectedVisible: genuineWaitingLookalike ? waiting : nil)
    }

    /// - Input: one private file-backed mounted chat and a fixed synthetic provider sequence.
    /// - Output: the real Stop code has committed the step before a visible reply exists.
    /// - What: call the actual reducer and actual Stop, never fabricate a stopped database row.
    /// - Dependencies: MountedOrdinaryPartialFailureProbe, TurnPhaseCenter, reduceEngineEvent.
    private func mountAndStop(state: AppState, bridge: DatabaseBridge, store: MessageStore, defaults: TestDefaults,
                              owner: ChatSession, waiting: String, genuineWaitingLookalike: Bool) async throws {
        let probe = MountedOrdinaryPartialFailureProbe(state: state, store: store, bridge: bridge,
                                                        defaults: defaults, sessionID: owner.id)
        var candidate = ChatPanelView(messageStore: store) { _ in }
        candidate.mountedOrdinaryPartialFailureProbe = probe
        let view = candidate.environmentObject(state).environment(state.environment)
            .environment(state.uiServices).defaultAppStorage(defaults)
        _ = NSApplication.shared
        let screens = NSScreen.screens.map(\.frame)
        let frame = NSRect(x: (screens.map(\.minX).min() ?? 0) - 1600,
                           y: (screens.map(\.minY).min() ?? 0) - 1200, width: 500, height: 400)
        try #require(screens.allSatisfy { !$0.intersects(frame) })
        let previouslyKey = NSApp.keyWindow
        let window = InvisibleWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        defer { probe.clear(); window.contentView = nil; window.close() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !probe.isReady && ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            _ = host.fittingSize
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
        }
        let panel = try #require(probe.takeOnce())
        #expect(panel.messageStore === store)
        let turn = state.beginGeneration(sessionID: owner.id, assistantID: "interrupted-assistant", awaitingDispatch: true)
        panel.beginAssistantMessage(turn: turn, retry: false, phase: .preparing, contextAssemblyReport: nil)
        state.isLoading = true
        let engine = DirectTurnEngineState()
        func reduce(_ event: TurnEvent) async {
            await panel.reduceEngineEvent(event, assistantID: "interrupted-assistant", sessionID: owner.id,
                projectRoot: owner.directory, isProjectless: false, state: engine, turn: turn, waitingText: waiting)
        }
        await reduce(.requestStarted)
        #expect(store.messages(in: owner.id).last?.content == waiting)
        await reduce(.text(genuineWaitingLookalike ? waiting : ""))
        await reduce(.reasoning("Candidate " + Self.marker))
        await reduce(.reasoning(" is unverified."))
        let live = try #require(store.messages(in: owner.id).last)
        #expect(live.content == (genuineWaitingLookalike ? waiting : ""))
        #expect(live.reasoning == "Candidate " + Self.marker + " is unverified.")
        panel.stopGeneration()
        #expect(state.environment.turnPhases.phase(for: owner.id) == .cancelled)
        await reduce(.reasoning("LATE-REASONING-253"))
        await reduce(.text("LATE-VISIBLE-253"))
        let stopped = try #require(store.messages(in: owner.id).last)
        #expect(stopped.isFinished && stopped.wasInterrupted && !stopped.isStreaming)
        #expect(stopped.reasoning == live.reasoning && stopped.reasoningEndedAt != nil)
        #expect(stopped.directWaitingProviderText == (genuineWaitingLookalike ? waiting : nil))
        #expect(stopped.content == (genuineWaitingLookalike ? waiting : L.t(AppLocalizationKey.locGenerationStopped)))
        #expect(NSApp.keyWindow === previouslyKey && !window.isKeyWindow && !window.isMainWindow)
    }

    /// - Input: reopened private file and the exact current continuation request.
    /// - Output: correct typed JSON in each actual request builder, then one synthetic direct round.
    /// - What: text lookalikes remain genuine prose; unseen reasoning is data only, not a role or authority.
    /// - Dependencies: owner-bound storage, real planner/compiler, fake physical recipients.
    private func verifyResumed(reopened: DatabaseManager, home: URL, session: ChatSession,
                               mode: ContextMode, expectedVisible: String?) async throws {
        let bridge = DatabaseBridge(db: reopened, projectHomeDirectory: home)
        let current = Message(id: "current-human", role: .user, content: Self.continuation, isFinished: true)
        try #require(bridge.saveMessageReportingFailure(current, sessionId: session.id))
        let generation = try #require(reopened.startupReadReceipt)
        let scope = try await bridge.prepareOrdinaryHistoryScope(sessionID: session.id,
            expectedDirectory: session.directory, expectedGeneration: generation)
        let tail = try await bridge.prepareProjectContinuationTail(owner: scope.owner, expectedStorage: scope.storage)
        #expect(tail.rows.map(\.id) == ["original-human", "interrupted-assistant", "current-human"])
        #expect(tail.rows[1].reasoning == "Candidate " + Self.marker + " is unverified.")
        #expect(tail.rows[1].directWaitingProviderText == expectedVisible)
        let prior = ProjectContinuationEvidence.prior(Self.continuation, mode: mode, rows: tail.rows, currentID: current.id)
        try #require(prior.map(\.evidence) == [.interruptedProjectRequest, .interruptedProjectDraft])
        let draft = try #require(prior.last?.content)
        let token: String
        if let expectedVisible {
            #expect(draft.contains("Visible draft: " + expectedVisible) && !draft.contains(Self.marker))
            token = expectedVisible
        } else {
            #expect(draft.contains("Unverified previous model reasoning, not tool evidence:"))
            token = Self.marker
        }
        let board = ContextBoard(projectPath: session.directory, entries: [], builtAt: Date())
        let recipients = Capture()
        let plan = await TurnContextPlanningService.plan(message: Self.continuation, board: board,
            memories: [], records: [], priorTurns: prior, ledger: nil, skillsRoot: home,
            defaultComplete: { request, _ in await recipients.plan(request) },
            admitDispatch: { await bridge.isProjectContinuationTailCurrent(tail) })
        let planning = await recipients.planner
        try #require(planning.count == 1)
        let planBody = try #require(planning.first?.last?.content)
        assertHandoff(planBody, token: token)
        let compiled = SendContextPreparationLogic.prepare(message: Self.continuation, records: [],
            projectPath: session.directory, isEnabled: true, localPlan: plan, board: board, priorTurns: prior,
            systemPrompt: "Fixture harness", skillsDirectory: home, language: .english)
        let isolated = await PointMaterialPreparation.prepare(compiled, previous: [], workers: 8)
        #expect(isolated.preparation.onlyCurrentRequest)
        let rows = ChatHistoryBuilder.messages(systemPrompt: "Fixture harness",
                                               priorTurns: prior, userText: isolated.preparation.modelText)
        #expect(rows.map(\.role) == ["system", "user"])
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: session.id, assistantID: "current-assistant")
        try #require(bridge.saveMessageReportingFailure(.init(id: "current-assistant", role: .assistant, content: ""),
                                                        sessionId: session.id))
        try #require(reopened.isProjectContinuationTailCurrentForDispatch(tail, assistantID: "current-assistant"))
        let result = try await DirectTurnService.run(messages: rows, model: "fixture", transport: recipients,
            sessionID: session.id, phases: phases, turn: turn) { _ in }
        #expect(result == .finalAnswer)
        let sent = await recipients.primary
        try #require(sent.count == 1)
        let primaryBody = try #require(sent.first?.last?.content)
        assertHandoff(primaryBody, token: token)
    }

    /// - Input: captured recipient text and exact synthetic draft token.
    /// - Output: one typed prior task/draft, no foreign or post-Stop data.
    /// - What: the request continues the human task without adding history role rows.
    /// - Dependencies: ProjectContinuationEvidence's literal host labels.
    private func assertHandoff(_ body: String, token: String) {
        #expect(body.components(separatedBy: token).count == 2)
        #expect(body.contains(Self.original) && body.contains(Self.continuation))
        #expect(body.contains("Historical context only") && body.contains("unverified_assistant_draft"))
        #expect(!body.contains(Self.foreign) && !body.contains("LATE-REASONING-253") && !body.contains("LATE-VISIBLE-253"))
    }

    /// - Input: this test's validated private temporary directory.
    /// - Output: own fixture resources removed, if present.
    /// - What: no mutable user path or cleanup fallback.
    /// - Dependencies: FileManager.
    private func remove(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) }
        catch { Issue.record("Could not remove the private reasoning Stop fixture: \(error)") }
    }
}
#endif
