import Darwin
import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Real ordinary H05, captured runtime and stored native round. Only the model
/// transport is scripted; browser I/O is the actual myCoder localhost client.
/// This does not certify AppState, a mounted window, a live engine or provider.
@MainActor
@Suite("Ordinary Direct captured browser service and full stored chronology", .serialized,
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                  && AppLog.scopedTestLogDestination != nil))
struct CapturedOrdinaryBrowserServiceTests {
    private static let sessionA = "ordinary-owned-A"
    private static let sessionB = "ordinary-owned-B"
    private static let callID = "owned-native-browser-read"
    private static let userText = "Read the synthetic page and compare earlier e\u{0301} notes."
    private static let system = "Synthetic ordinary captured browser service."
    private static let answer = "The synthetic page was read."
    private static let foreign = "FOREIGN_CHAT_MUST_STAY_UNCHANGED"
    private static let args = "{ \"url\" : \"https://example.invalid/owned-fence-fixture\" }"

    @MainActor private final class Presenter: TurnApprovalPresenter {
        private(set) var presented = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) { presented += approvals.count }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private actor Wire: ChatTransport {
        enum FixtureError: Error { case unexpectedRound }
        private var requests: [[DirectChatMessage]] = []
        private var schemaNames: [[String]] = []
        private let rounds: [[TransportEvent]]
        private let authorize: DirectRequestDispatch.Authorization

        init(call: NativeToolCall, answer: String, authorize: @escaping DirectRequestDispatch.Authorization = {}) {
            self.authorize = authorize
            rounds = [
                [.requestStarted, .toolCall(call), .finish(reason: "tool_calls")],
                [.requestStarted, .text(answer), .finish(reason: "stop")]
            ]
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            try await authorize()
            let index = requests.count
            guard rounds.indices.contains(index) else { throw FixtureError.unexpectedRound }
            requests.append(request.messages)
            schemaNames.append(request.tools?.map(\.name) ?? [])
            let events = rounds[index]
            return AsyncThrowingStream { stream in
                for event in events { stream.yield(event) }
                stream.finish()
            }
        }

        func captured() -> [[DirectChatMessage]] { requests }
        func advertised() -> [[String]] { schemaNames }
    }

    /// - Input: explicit test scratch and its independently scoped log.
    /// - Output: only the existing current owner's private directory.
    /// - What: never read HOME, a real application profile or an ambient temp fallback.
    /// - Dependencies: AppLog, realpath, lstat.
    private func scratch() throws -> URL {
        try #require(TestRunDetector.isRunningTests && getuid() != 0 && geteuid() == getuid())
        let log = try #require(AppLog.scopedTestLogDestination)
        let raw = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0))
        let parts = raw.split(separator: "/")
        try #require(!parts.isEmpty && !parts.contains(".") && !parts.contains(".."))
        let spelling = "/" + parts.joined(separator: "/")
        let canonical = spelling.hasPrefix("/tmp/") || spelling.hasPrefix("/var/folders/")
            ? "/private" + spelling : spelling
        try #require(canonical.hasPrefix("/private/tmp/") || canonical.hasPrefix("/private/var/folders/"))
        let pointer = try #require(canonical.withCString { realpath($0, nil) })
        defer { free(pointer) }
        try #require(String(cString: pointer) == canonical)
        let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
        let logPointer = try #require(logRoot.withCString { realpath($0, nil) })
        defer { free(logPointer) }
        let logCanonical = String(cString: logPointer)
        try #require(logCanonical.utf8.elementsEqual(canonical.utf8))
        var info = stat()
        let status = canonical.withCString { lstat($0, &info) }
        let directory = info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        let privateMode = info.st_mode & mode_t(0o7777) == mode_t(0o700)
        try #require(status == 0 && directory && privateMode && info.st_uid == geteuid())
        return URL(fileURLWithPath: canonical, isDirectory: true)
    }

    @Test("Persisted ordinary history, visible B change, real captured browser read and subsequent exact native replay")
    func ordinaryStoredBrowserRoundTrip() async throws {
        let scratch = try scratch()
        let project = scratch.appendingPathComponent("ordinary-browser-service-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: project) }
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = project.path
        let owner = OrdinaryStoredHistoryOwner(sessionID: Self.sessionA, storedProjectID: root, storedDirectory: root)
        try db.insertProject(id: root, name: "Synthetic ordinary browser project", path: root)
        for id in [Self.sessionA, Self.sessionB] {
            try db.insertSession(id: id, projectId: root, title: id, directory: root)
        }
        var expectedRoles = ["system"]
        var expectedContent = [Self.system]
        for index in 0..<65 {
            let question = "Earlier question \(index) — e\u{0301}"
            let answer = "Earlier answer \(index) — é"
            try db.insertMessage(id: "old-u-\(index)", sessionId: Self.sessionA, role: "user",
                                  content: question, isFinished: true)
            try db.insertMessage(id: "old-a-\(index)", sessionId: Self.sessionA, role: "assistant",
                                  content: answer, isFinished: true)
            expectedRoles += ["user", "assistant"]
            expectedContent += [question, answer]
        }
        expectedRoles.append("user")
        expectedContent.append(Self.userText)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
        let phases = TurnPhaseCenter()
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = Self.sessionA
        store.append(.init(id: "foreign-u", role: .user, content: Self.foreign, isFinished: true), to: Self.sessionB)
        store.append(.init(id: "current-u", role: .user, content: Self.userText, isFinished: true), to: Self.sessionA)
        let turn = phases.begin(sessionID: Self.sessionA, assistantID: "current-a")
        store.append(.init(id: "current-a", role: .assistant, content: "", isStreaming: true), to: Self.sessionA)
        let admission = OrdinaryDirectHistoryInput(userID: "current-u", directory: root,
                                                   rawAuthoredText: Self.userText, knownNotices: [])
        let prepared = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: Self.userText, directParts: [], system: Self.system, dialect: .native,
            bridge: bridge, store: store, phases: phases)
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        try prepared.admitDispatch(store: store, phases: phases)
        #expect(prepared.messages.map(\.role) == expectedRoles)
        #expect(prepared.messages.map { Data($0.content.utf8) } == expectedContent.map { Data($0.utf8) })

        let browser = try CapturedBrowserFenceLoopback(heldPath: "/not-held")
        let port = try await browser.start()
        defer { browser.stop() }
        let client = AntiBrowserAutomationBridge(tabKey: CapturedBrowserFenceLoopback.expectedKey, apiPort: port, profileDir: nil)
        client.engineBootstrap = nil
        let decision = HarnessDecision(intent: .research, profile: .standard, modules: [], instructions: [],
            usesPlannerInstructions: false, source: .planner, reason: "synthetic ordinary browser owner",
            isGeneral: false, tools: [.browserFetch])
        let contract = TurnToolContract(decision: decision, message: Self.userText,
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
            agentMode: .build, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [], capturedMCPBindings: [])
        let captured = try #require(contract.capturedAdmission)
        let schemas = try #require(contract.nativeTools(supported: true))
        try #require(schemas.contains(where: { $0.name == "browser_fetch" }))
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: Self.sessionA, messageId: "current-a",
            accessLevel: .askBeforeChanges, homeDirectory: project,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: project)))
        executor.bridge = client
        let presenter = Presenter()
        let tools = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: "current-a", sessionID: Self.sessionA, projectRoot: root, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: phases, turn: turn, advertisedTools: captured,
            capturedScopeCurrent: {
                guard prepared.matchesCapturedAdmission(admission, store: store, phases: phases) else { return false }
                do { try prepared.admitDispatch(store: store, phases: phases); return true }
                catch { return false }
            })
        let call = NativeToolCall(id: Self.callID, name: "browser_fetch", arguments: Self.args)
        let wire = Wire(call: call, answer: Self.answer)
        let switched = SendableBox(false)
        let events = SendableBox<[TurnEvent]>([])
        let completion = try await DirectTurnService.run(messages: prepared.messages, model: "fixture", nativeTools: schemas,
            transport: wire, tools: tools, sessionID: Self.sessionA, phases: phases, turn: turn,
            historyCapture: prepared.capture) { event in
                events.mutate { $0.append(event) }
                await MainActor.run {
                    if case .finished = event { return }
                    guard phases.receive(event, for: turn) else { return }
                    switch event {
                    case .requestStarted:
                        if switched.update({ old in defer { old = true }; return !old }) {
                            #expect(browser.receipts.isEmpty && phases.isActive(turn))
                            store.currentSessionID = Self.sessionB
                        }
                    case .toolStarted(let name, let arguments, let callID):
                        let args = TurnArtifactsLogic.timelineArguments(tool: name, arguments: arguments, projectRoot: root)
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                            row.parts.append(.toolCall(name: name, args: args, result: nil, callID: callID))
                        }
                    case .toolFinished(_, let callID, let result):
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                            row.parts = row.parts.map { part in
                                guard case .toolCall(let name, let args, _, let id) = part, id == callID else { return part }
                                return .toolCall(name: name, args: args, result: result, callID: id)
                            }
                        }
                    case .text(let text):
                        _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                    default: break
                    }
                }
            }
        #expect(completion == .finalAnswer && switched.value && presenter.presented == 0)
        #expect(browser.refusals == 0)
        #expect(browser.receipts.map(\.path) == ["/page/navigate", "/page/state", "/page/text"])
        for request in browser.receipts {
            let body = try #require(try JSONValue.decode(request.body).objectValue)
            #expect(body["tab_key"]?.stringValue?.utf8.elementsEqual(CapturedBrowserFenceLoopback.expectedKey.utf8) == true)
        }
        let posts = await wire.captured()
        let names = await wire.advertised()
        try #require(posts.count == 2 && names.count == 2)
        #expect(names == [schemas.map(\.name), schemas.map(\.name)])
        #expect(posts[0].map(\.role) == expectedRoles)
        #expect(posts[0].map { Data($0.content.utf8) } == expectedContent.map { Data($0.utf8) })
        let first = try wireBytes(posts[0])
        try #require(posts[1].count == posts[0].count + 2)
        #expect(try wireBytes(Array(posts[1].prefix(posts[0].count))) == first)
        let native = try #require(posts[1][posts[0].count].toolCalls)
        try #require(native.count == 1)
        #expect(native[0].id == Self.callID && native[0].name == call.name)
        #expect(native[0].arguments.utf8.elementsEqual(Self.args.utf8))
        let result = try #require(posts[1].last)
        #expect(result.role == "tool" && result.toolCallID == Self.callID)
        #expect(result.content.contains(CapturedBrowserFenceLoopback.expectedMarker))
        #expect(events.value.contains { event in
            if case .externalSourceRead = event { return true }; return false
        })

        #expect(store.deliverTerminalAssistantReply(for: turn, phases: phases, ordinaryTerminal: .completed,
            finish: { phases.move(to: .finished, for: $0) }, fill: { $0.content = Self.answer }))
        let saved = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
            includeOrdinaryWireLedger: true)
        let row = try #require(saved.recordedTurns.first(where: { $0.isCurrent }))
        #expect(saved.recordedTurns.filter(\.isCurrent).count == 1 && row.turn.state == .completed)
        let nativeBatches = row.turn.events.compactMap { stamped -> OrdinaryWireHistory.NativeBatch? in
            if case .native(let batch) = stamped.event { return batch }; return nil
        }
        try #require(nativeBatches.count == 1)
        let batch = nativeBatches[0]
        try #require(batch.calls.count == 1 && batch.results.count == 1)
        #expect(batch.wireWasAppended && batch.calls[0].id == Self.callID)
        #expect(batch.calls[0].arguments.utf8.elementsEqual(Self.args.utf8))
        #expect(batch.results[0].callID == Self.callID && batch.results[0].kind == .observed)
        #expect(batch.results[0].wireText?.utf8.elementsEqual(result.content.utf8) == true)
        #expect(saved.entries.last?.record.content == Self.answer && saved.entries.last?.record.isFinished == true)
        #expect(store.currentSessionID == Self.sessionB)
        #expect(try db.getMessagesBySession(sessionId: Self.sessionB).map(\.content) == [Self.foreign])
        store.unbindOrdinaryWirePresentation(prepared.binding)

        let followup = "Continue the synthetic ordinary task."
        store.append(.init(id: "next-u", role: .user, content: followup, isFinished: true), to: Self.sessionA)
        let successor = phases.begin(sessionID: Self.sessionA, assistantID: "next-a")
        store.append(.init(id: "next-a", role: .assistant, content: "", isStreaming: true), to: Self.sessionA)
        let replay = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: "next-u", directory: root, rawAuthoredText: followup, knownNotices: []),
            turn: successor, modelText: followup, directParts: [], system: Self.system, dialect: .native,
            bridge: bridge, store: store, phases: phases)
        defer { store.unbindOrdinaryWirePresentation(replay.binding) }
        try #require(replay.messages.count == posts[1].count + 2)
        #expect(try wireBytes(Array(replay.messages.prefix(posts[1].count))) == wireBytes(posts[1]))
        #expect(replay.messages.suffix(2).map(\.content) == [Self.answer, followup])
        #expect(store.currentSessionID == Self.sessionB)
        #expect(browser.receipts.count == 3)
    }


    enum ApprovalScenario: String, CaseIterable, Sendable {
        case allowClick, denyClick, stoppedClick, replacedClick
        case planClick, composeClick, planScript, composeScript, planRead, composeRead

        var mode: AgentMode {
            switch self {
            case .planClick, .planScript, .planRead: .plan
            case .composeClick, .composeScript, .composeRead: .compose
            default: .build
            }
        }

        var needsCard: Bool { mode == .build }
        var retired: Bool { self == .stoppedClick || self == .replacedClick }
        var performsRead: Bool { self == .allowClick || self == .planRead || self == .composeRead }
        var arguments: String {
            let url = CapturedBrowserFenceLoopback.expectedTarget
            switch self {
            case .planRead, .composeRead: return "{ \"url\" : \"\(url)\" }"
            case .planScript, .composeScript: return "{ \"url\" : \"\(url)\", \"script\" : \"document.title\" }"
            default: return "{ \"url\" : \"\(url)\", \"click\" : \"button.fixture\" }"
            }
        }

        var expectedREST: [String] {
            if self == .allowClick {
                return ["/page/navigate", "/page/state", "/page/evaluate", "/tabs", "/act/click", "/page/text"]
            }
            return performsRead ? ["/page/navigate", "/page/state", "/page/text"] : []
        }
    }

    /// A real isolated approval mailbox, deliberately not a view or a provider.
    /// The synthetic test controls the verdict on its one exact original card.
    @MainActor private final class HeldPresenter: TurnApprovalPresenter {
        let center = ToolApprovalCenter(events: AppEventBus())
        private(set) var cards: [PendingToolApproval] = []

        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            #expect(assistantID == "current-a")
            for approval in approvals {
                cards.append(approval)
                center.register(approval, sessionID: CapturedOrdinaryBrowserServiceTests.sessionA, assistantID: assistantID)
            }
        }

        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool {
            #expect(assistantID == "current-a")
            // Resolution may be buffered before this actor reaches awaitVerdict;
            // the external test checks the exact registration before resolving.
            return await center.awaitVerdict(id: approval.id)
        }

        func presentQuestion(_ pending: PendingQuestionRequest?) {
            #expect(pending == nil)
        }
    }

    @Test("Ordinary H05 manual browser click: exact original card before physical REST; denied/stale/read-only controls",
          arguments: ApprovalScenario.allCases)
    func ordinaryStoredBrowserManualClick(scenario: ApprovalScenario) async throws {
        let scratch = try scratch()
        let project = scratch.appendingPathComponent("ordinary-browser-approval-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: project) } // best-effort: own generated fixture
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let root = project.path
        let owner = OrdinaryStoredHistoryOwner(sessionID: Self.sessionA, storedProjectID: root, storedDirectory: root)
        try db.insertProject(id: root, name: "Synthetic ordinary browser approval", path: root)
        for id in [Self.sessionA, Self.sessionB] {
            try db.insertSession(id: id, projectId: root, title: id, directory: root)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: project)
        let phases = TurnPhaseCenter()
        let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
        store.currentSessionID = Self.sessionA
        store.append(.init(id: "foreign-u", role: .user, content: Self.foreign, isFinished: true), to: Self.sessionB)
        let prompt = scenario.needsCard ? "Click the synthetic fixture button." : "Read the synthetic fixture only."
        store.append(.init(id: "current-u", role: .user, content: prompt, isFinished: true), to: Self.sessionA)
        let turn = phases.begin(sessionID: Self.sessionA, assistantID: "current-a")
        store.append(.init(id: "current-a", role: .assistant, content: "", isStreaming: true), to: Self.sessionA)
        let admission = OrdinaryDirectHistoryInput(userID: "current-u", directory: root,
                                                    rawAuthoredText: prompt, knownNotices: [])
        let prepared = try await OrdinaryDirectHistorySendService.prepare(admission, turn: turn,
            modelText: prompt, directParts: [], system: Self.system, dialect: .native,
            bridge: bridge, store: store, phases: phases)
        defer { store.unbindOrdinaryWirePresentation(prepared.binding) }
        try prepared.admitDispatch(store: store, phases: phases)

        let browser = try CapturedBrowserFenceLoopback(heldPath: "/not-held")
        let port = try await browser.start()
        defer { browser.stop() }
        let client = AntiBrowserAutomationBridge(tabKey: CapturedBrowserFenceLoopback.expectedKey, apiPort: port, profileDir: nil)
        client.engineBootstrap = nil
        let decision = HarnessDecision(intent: .research, profile: .standard, modules: [], instructions: [],
            usesPlannerInstructions: false, source: .planner, reason: "synthetic browser approval",
            isGeneral: false, tools: [.browserFetch])
        let contract = TurnToolContract(decision: decision, message: prompt,
            route: .openAICompatible(baseURL: "http://127.0.0.1:1/v1", apiKey: nil, model: "fixture"),
            agentMode: scenario.mode, profile: nil, size: .large, goal: false, all: false,
            plannerUnavailable: false, mcpTools: [], capturedMCPBindings: [])
        let captured = try #require(contract.capturedAdmission)
        let schemas = try #require(contract.nativeTools(supported: true))
        try #require(schemas.contains { $0.name == "browser_fetch" })
        // Full access must still never authorize a read-only mode's click or script.
        let level: AccessLevel = scenario.needsCard ? .askBeforeChanges : .fullAccess
        var executor = ProjectWebToolExecutor(projectRoot: root, sessionId: Self.sessionA, messageId: "current-a",
            accessLevel: level, homeDirectory: project,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: project)))
        executor.bridge = client
        executor.planWorkspaceRedirect = scenario.mode == .plan
        let presenter = HeldPresenter()
        let tools = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: presenter,
            assistantID: "current-a", sessionID: Self.sessionA, projectRoot: root, agentMode: scenario.mode,
            accessLevel: { level }, phases: phases, turn: turn, advertisedTools: captured,
            capturedScopeCurrent: {
                guard prepared.matchesCapturedAdmission(admission, store: store, phases: phases) else { return false }
                do { try prepared.admitDispatch(store: store, phases: phases); return true }
                catch { return false }
            })
        let call = NativeToolCall(id: Self.callID, name: "browser_fetch", arguments: scenario.arguments)
        // The scripted model transport retains actual admission before each new logical round.
        // Its answer is intentionally neutral even when the runtime refused the tool.
        let answer = "Synthetic approval decision processed."
        let wire = Wire(call: call, answer: answer, authorize: { try prepared.admitDispatch(store: store, phases: phases) })
        let events = SendableBox<[TurnEvent]>([])
        let done = SendableBox(false)
        let task = Task { @MainActor in
            defer { done.mutate { $0 = true } }
            return try await DirectTurnService.run(messages: prepared.messages, model: "fixture", nativeTools: schemas,
                transport: wire, tools: tools, sessionID: Self.sessionA, phases: phases, turn: turn,
                historyCapture: prepared.capture) { event in
                    events.mutate { $0.append(event) }
                    await MainActor.run {
                        if case .finished = event { return }
                        guard phases.receive(event, for: turn) else { return }
                        switch event {
                        case .toolStarted(let name, let arguments, let callID):
                            let args = TurnArtifactsLogic.timelineArguments(tool: name, arguments: arguments, projectRoot: root)
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                                row.parts.append(.toolCall(name: name, args: args, result: nil, callID: callID))
                            }
                        case .toolFinished(_, let callID, let result):
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { row in
                                row.parts = row.parts.map { part in
                                    guard case .toolCall(let name, let args, _, let id) = part, id == callID else { return part }
                                    return .toolCall(name: name, args: args, result: result, callID: id)
                                }
                            }
                        case .text(let text):
                            _ = store.updateLiveAssistantReply(for: turn, phases: phases) { $0.content = text }
                        default: break
                        }
                    }
                }
        }
        do {
            try await resolveBrowserApproval(scenario, presenter: presenter, browser: browser, store: store,
                                              phases: phases, turn: turn, done: done)
            for _ in 0..<400 where !done.value { try await Task.sleep(for: .milliseconds(20)) }
            try #require(done.value, "The fenced synthetic turn must settle")
            let completion = await task.result
            try await verifyBrowserApprovalResult(scenario, completion: completion, browser: browser, wire: wire,
                events: events.value, db: db, owner: owner, prepared: prepared, store: store, phases: phases,
                turn: turn, call: call, answer: answer)
        } catch {
            task.cancel()
            presenter.center.cancelPending(in: Self.sessionA)
            _ = await task.result
            throw error
        }
        #expect(presenter.cards.count == (scenario.needsCard ? 1 : 0))
        #expect(presenter.center.allPendingApprovals().isEmpty && browser.refusals == 0)
        #expect(store.currentSessionID == Self.sessionB)
        #expect(try db.getMessagesBySession(sessionId: Self.sessionB).map(\.content) == [Self.foreign])
    }

    /// Observe the actual awaiting-approval checkpoint before delivering any verdict.
    private func resolveBrowserApproval(_ scenario: ApprovalScenario, presenter: HeldPresenter,
        browser: CapturedBrowserFenceLoopback, store: MessageStore, phases: TurnPhaseCenter,
        turn: TurnPhaseCenter.Turn, done: SendableBox<Bool>) async throws {
        for _ in 0..<250 where !done.value && presenter.cards.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        if scenario.needsCard {
            let pending = presenter.center.allPendingApprovals()
            try #require(!done.value && pending.count == 1 && presenter.cards.count == 1)
            let row = pending[0]
            #expect(row.sessionID == Self.sessionA && row.assistantID == "current-a")
            #expect(row.approval == presenter.cards[0] && row.approval.tool == "browser_fetch")
            #expect(phases.phase(for: Self.sessionA) == .awaitingApproval(tool: "browser_fetch"))
            try #require(browser.receipts.isEmpty && browser.refusals == 0,
                         "Even navigate must wait for the original click verdict")
            store.currentSessionID = Self.sessionB
            #expect(presenter.center.pendingApprovals(in: Self.sessionB).isEmpty)
            #expect(presenter.center.pendingApprovals(in: Self.sessionA) == [row.approval])
            if scenario == .stoppedClick { _ = phases.move(to: .cancelled, for: turn) }
            if scenario == .replacedClick {
                let replacement = phases.begin(sessionID: Self.sessionA, assistantID: "current-a")
                try #require(replacement != turn && phases.isActive(replacement))
            }
            if scenario.retired { try #require(!phases.isActive(turn)) }
            // A positive late verdict must not revive a retired or replaced turn.
            presenter.center.resolve(id: row.approval.id, approved: scenario != .denyClick)
        } else {
            try #require(presenter.cards.isEmpty && done.value, "Read-only modes must not wait for a click/script card")
            store.currentSessionID = Self.sessionB
        }
    }

    /// Assert the original model-result linkage and actual REST bytes, not a permission predicate.
    private func verifyBrowserApprovalResult(_ scenario: ApprovalScenario,
        completion: Result<TurnEngine.Completion, Error>, browser: CapturedBrowserFenceLoopback, wire: Wire,
        events: [TurnEvent], db: DatabaseManager, owner: OrdinaryStoredHistoryOwner,
        prepared: PreparedOrdinaryDirectHistory, store: MessageStore, phases: TurnPhaseCenter,
        turn: TurnPhaseCenter.Turn, call: NativeToolCall, answer: String) async throws {
        #expect(browser.receipts.map(\.path) == scenario.expectedREST)
        for receipt in browser.receipts where !receipt.body.isEmpty {
            let body = try #require(try JSONValue.decode(receipt.body).objectValue)
            if receipt.path == "/act/click" {
                #expect(body["x"]?.doubleValue == 10 && body["y"]?.doubleValue == 20)
                #expect(body["tab_key"] == nil) // existing active-input contract; no claim of external atomicity
            } else {
                #expect(body["tab_key"]?.stringValue?.utf8.elementsEqual(CapturedBrowserFenceLoopback.expectedKey.utf8) == true)
            }
        }
        let posts = await wire.captured()
        let names = await wire.advertised()
        #expect(names.allSatisfy { $0.contains("browser_fetch") })
        let started = events.contains { event in
            if case .toolStarted = event { return true }; return false
        }
        if scenario.retired {
            guard case .failure(let error) = completion else {
                Issue.record("A stale approved click returned a completed turn")
                return
            }
            #expect(error is CancellationError && posts.count == 1 && !phases.isActive(turn))
            #expect(!events.contains(.finished(finishReason: "stop")))
            #expect(!started && store.message(id: "current-a")?.content != answer)
            let saved = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
                includeOrdinaryWireLedger: true)
            let row = try #require(saved.recordedTurns.first(where: { $0.isCurrent }))
            #expect(row.turn.state != .completed)
            let batches = row.turn.events.compactMap { stamped -> OrdinaryWireHistory.NativeBatch? in
                if case .native(let batch) = stamped.event { return batch }; return nil
            }
            try #require(batches.count == 1 && batches[0].calls.count == 1)
            #expect(batches[0].calls[0].id == call.id)
            #expect(!batches[0].results.contains { $0.kind == .observed })
            #expect(saved.entries.last?.record.content != answer)
            if scenario == .replacedClick {
                let successor = try #require(phases.turn(for: Self.sessionA))
                #expect(successor != turn && phases.isActive(successor))
            }
            return
        }
        #expect(try completion.get() == .finalAnswer)
        try #require(posts.count == 2)
        #expect(try wireBytes(posts[0]) == wireBytes(prepared.messages))
        try #require(posts[1].count == posts[0].count + 2)
        #expect(try wireBytes(Array(posts[1].prefix(posts[0].count))) == wireBytes(posts[0]))
        let native = try #require(posts[1][posts[0].count].toolCalls)
        try #require(native.count == 1)
        #expect(native[0].id == call.id && native[0].name == call.name)
        #expect(native[0].arguments.utf8.elementsEqual(call.arguments.utf8))
        let result = try #require(posts[1].last)
        #expect(result.role == "tool" && result.toolCallID == call.id)
        if scenario.performsRead {
            #expect(result.content.contains(CapturedBrowserFenceLoopback.expectedMarker))
        } else {
            let expected = scenario == .denyClick
                ? "user denied permission: browser_fetch was not executed."
                : PlanModeToolPolicy.deniedReason
            #expect(result.content == expected && !result.content.contains(CapturedBrowserFenceLoopback.expectedMarker))
        }
        #expect(started == scenario.performsRead)
        let externalRead = events.contains { event in
            if case .externalSourceRead = event { return true }; return false
        }
        #expect(externalRead == scenario.performsRead)
        #expect(store.deliverTerminalAssistantReply(for: turn, phases: phases, ordinaryTerminal: .completed,
            finish: { phases.move(to: .finished, for: $0) }, fill: { $0.content = answer }))
        let saved = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: prepared.binding.storage,
            includeOrdinaryWireLedger: true)
        let row = try #require(saved.recordedTurns.first(where: { $0.isCurrent }))
        #expect(row.turn.state == .completed)
        let batches = row.turn.events.compactMap { stamped -> OrdinaryWireHistory.NativeBatch? in
            if case .native(let batch) = stamped.event { return batch }; return nil
        }
        try #require(batches.count == 1 && batches[0].calls.count == 1 && batches[0].results.count == 1)
        let batch = batches[0]
        #expect(batch.wireWasAppended && batch.calls[0].id == call.id)
        #expect(batch.calls[0].arguments.utf8.elementsEqual(call.arguments.utf8))
        #expect(batch.results[0].callID == call.id && batch.results[0].kind == (scenario.performsRead ? .observed : .denied))
        #expect(batch.results[0].wireText?.utf8.elementsEqual(result.content.utf8) == true)
        #expect(saved.entries.last?.record.content == answer && saved.entries.last?.record.isFinished == true)
    }

    /// - Input: logical provider messages captured by the fake transport.
    /// - Output: deterministic JSON using the real direct message serializer.
    /// - What: compare exact UTF-8 native IDs, raw arguments and content, not DirectChatMessage.==.
    /// - Dependencies: JSONValue, DirectChatMessage.openAIWireJSON.
    private func wireBytes(_ messages: [DirectChatMessage]) throws -> Data {
        try JSONValue.array(messages.map { $0.openAIWireJSON() }).encoded()
    }
}
