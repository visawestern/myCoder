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

        init(call: NativeToolCall, answer: String) {
            rounds = [
                [.requestStarted, .toolCall(call), .finish(reason: "tool_calls")],
                [.requestStarted, .text(answer), .finish(reason: "stop")]
            ]
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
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

    /// - Input: logical provider messages captured by the fake transport.
    /// - Output: deterministic JSON using the real direct message serializer.
    /// - What: compare exact UTF-8 native IDs, raw arguments and content, not DirectChatMessage.==.
    /// - Dependencies: JSONValue, DirectChatMessage.openAIWireJSON.
    private func wireBytes(_ messages: [DirectChatMessage]) throws -> Data {
        try JSONValue.array(messages.map { $0.openAIWireJSON() }).encoded()
    }
}
