import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary successful alternating local reads count physical I/O, not wire results")
struct OrdinarySuccessfulReadAlternationTests {
    private actor FixtureTransport: ChatTransport {
        var rounds: [[TransportEvent]]
        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw FixtureError.exhausted }
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }

    private enum FixtureError: Error { case exhausted }

    private final class CountedReads: FileManager, @unchecked Sendable {
        let allowed: Set<Data>
        let paths = Mutex<[String]>([])
        init(_ paths: [String]) {
            allowed = Set(paths.map { Data($0.utf8) })
            super.init()
        }

        override func contentsOfDirectory(atPath path: String) throws -> [String] {
            paths.withLock { $0.append(path) }
            guard allowed.contains(Data(path.utf8)) else { throw CocoaError(.fileReadNoPermission) }
            return try super.contentsOfDirectory(atPath: path)
        }
    }

    private final class Presenter: TurnApprovalPresenter {
        private(set) var approvals = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            self.approvals += approvals.count
        }

        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @Test("A/B/A includes exactly two physical reads and a logical cached A, preserving literal filename bytes",
          arguments: [true, false])
    func successfulAlternation(native: Bool) async throws {
        try await exercise(native: native, firstUsesPathAlias: false)
    }

    @Test("An accepted literal filename path alias and byte-identical aliases retain physical proof at first read",
          arguments: [true, false])
    func successfulAliasedReceipt(native: Bool) async throws {
        // Verify the published canonical receipt key accepts the same exact
        // literal path aliases admitted by the actual list_dir validator.
        try await exercise(native: native, firstUsesPathAlias: true)
    }

    private struct Result {
        let kind: OrdinaryWireHistory.ResultKind
        let output: String?
        let call: NativeToolCall
        let receipt: OrdinaryPhysicalReadReceipt?
    }

    private func recordedResults(_ turn: OrdinaryWireHistory.Turn) throws -> [Result] {
        var output: [Result] = []
        for event in turn.events {
            switch event.event {
            case .native(let batch):
                #expect(batch.wireWasAppended)
                for result in batch.results {
                    let call = try #require(batch.calls.first {
                        $0.id.utf8.elementsEqual(result.callID.utf8)
                    })
                    output.append(.init(kind: result.kind, output: result.wireText,
                                        call: call.nativeCall, receipt: result.physicalRead))
                }
            case .emulated(let batch):
                for result in batch.observations {
                    let name = try #require(result.name)
                    let args = try #require(result.recordedArguments)
                    let call = NativeToolCall(name: name, arguments: args, argumentSource: .emulated)
                    output.append(.init(kind: try #require(result.resultKind), output: result.recordedResult,
                                        call: call, receipt: result.physicalRead))
                }
            default: break
            }
        }
        return output
    }

    private func round(_ id: String, name: String, arguments: [String: String],
                       native: Bool) throws -> [TransportEvent] {
        if native {
            return [.toolCall(.init(id: id, name: name, arguments: NativeToolCall.jsonArguments(arguments))),
                    .finish(reason: "tool_calls")]
        }
        let json = try JSONSerialization.data(withJSONObject: ["name": name, "args": arguments],
                                              options: [.sortedKeys])
        let text = "```tool\n" + String(decoding: json, as: UTF8.self) + "\n```"
        // The actual direct transport emits normalized calls as well as raw
        // provider text; the engine itself is not a raw tool-fence parser.
        let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
        try #require(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.name == name)
        #expect(call.argumentSource == .emulated)
        let expectedBytes = arguments.mapValues { Data($0.utf8) }
        let parsedBytes = call.emulatedArguments().mapValues { Data($0.utf8) }
        #expect(parsedBytes == expectedBytes)
        return [.text(text)] + calls.map(TransportEvent.toolCall) + [.finish(reason: "stop")]
    }

    private func exercise(native: Bool, firstUsesPathAlias: Bool) async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-ordinary-aba-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let a = "โฟลเดอร์ 'A'"
        let b = "folder \"B\""
        for (path, file) in [(a, "a.fixture"), (b, "b.fixture")] {
            let directory = root.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data("synthetic".utf8).write(to: directory.appendingPathComponent(file))
        }
        let exactPaths = [a, b].map { root.path + "/" + $0 }
        let reads = CountedReads(exactPaths)
        let presenter = Presenter()
        let session = "synthetic-session"
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: session, assistantID: "a")
        let user = OrdinaryWireHistory.CurrentUser(sessionID: session, rowID: "u",
                                                   content: .init("Read two synthetic directories."))
        let executor = ProjectWebToolExecutor(projectRoot: root.path, fileManager: reads,
            accessLevel: .askBeforeChanges, homeDirectory: root,
            services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
            presenter: presenter, assistantID: "a", sessionID: session, projectRoot: root.path,
            agentMode: .build, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let adapters = runtime.engineAdapters(capturePhysicalReadEvidence: true)
        let rounds = try [
            round("first-a", name: firstUsesPathAlias ? "LS" : "list_dir",
                  arguments: firstUsesPathAlias ? ["folder": a] : ["path": a], native: native),
            round("other-b", name: "list_dir",
                  arguments: firstUsesPathAlias ? ["path": b, "dir": b] : ["path": b], native: native),
            round("again-a", name: "LS", arguments: ["directory": a], native: native),
            [.text("Both synthetic directories are checked."), .finish(reason: "stop")],
        ]
        let engine = TurnEngine(transport: FixtureTransport(rounds), executor: adapters.executor,
                                approvals: adapters.approvals)
        let checkpoints = Mutex<[OrdinaryWireTurnCapture.Checkpoint]>([])
        let capture = OrdinaryWireTurnCapture(owner: .init(sessionID: session, userID: "u", assistantID: "a",
            attemptID: UUID()), currentUser: user, checkpoint: { step in checkpoints.withLock { $0.append(step) } })
        let request = TurnRequest(messages: [.init(role: "user", content: user.content.text)], model: "synthetic",
                                  toolMessageStyle: native ? .native : .text)
        #expect(try await engine.run(request, historyCapture: capture) { _ in } == .finalAnswer)
        let checkpoint = try #require(checkpoints.withLock { $0.last })
        let results = try recordedResults(checkpoint.turn)
        try #require(results.count == 3)
        #expect(reads.paths.withLock { $0.map { Data($0.utf8) } } == exactPaths.map { Data($0.utf8) })
        #expect(results.map(\.kind) == [.observed, .observed, .cachedReplay])
        #expect(results[0].output == "a.fixture")
        #expect(results[1].output == "b.fixture")
        #expect(results[2].output?.hasPrefix("a.fixture\n") == true)
        #expect(results[2].output?.contains("cached result returned") == true)
        #expect(results[2].receipt == nil)
        #expect(presenter.approvals == 0)
        for result in results.prefix(2) {
            let receipt = try #require(result.receipt)
            #expect(receipt.matches(call: result.call, returnedText: result.output))
            #expect(!receipt.matches(call: result.call, returnedText: "mismatched synthetic output"))
        }
    }
}
