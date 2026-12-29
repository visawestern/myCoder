import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary new turns cannot reuse a historical mutable-file read as current")
struct OrdinaryLocalReadFreshnessBoundaryTests {
    private typealias Wire = OrdinaryWireHistory
    private static let session = "synthetic-freshness-session"

    private actor FixtureTransport: ChatTransport {
        private var rounds: [[TransportEvent]]
        private(set) var requests: [[DirectChatMessage]] = []

        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.append(request.messages)
            guard !rounds.isEmpty else { throw FixtureError.exhausted }
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }

    private enum FixtureError: Error { case exhausted }

    private final class Presenter: TurnApprovalPresenter {
        private(set) var requests = 0
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            requests += approvals.count
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    private struct FileFacts: Equatable {
        let inode: UInt64
        let device: UInt64
        let size: UInt64
        let modified: Date
    }

    private struct RecordedRead {
        let turn: Wire.Turn
        let kind: Wire.ResultKind
        let output: String
        let receipt: OrdinaryPhysicalReadReceipt
        let transmittedHistory: [DirectChatMessage]
    }

    @Test("Actual same-inode/size/restored-mtime rewrite requires a new physical read; explicit unchanged repeat stays fresh",
          arguments: [true, false])
    func changedAndUnchangedNewTurns(native: Bool) async throws {
        let root = try makeRoot()
        defer {
            // Only this fixture owns the uniquely created synthetic directory.
            try? FileManager.default.removeItem(at: root)
        }
        let fixture = root.appendingPathComponent("fixture.txt")
        let oldText = "version-one"
        let newText = "version-two"
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(oldText.utf8.count == newText.utf8.count)
        try Data(oldText.utf8).write(to: fixture)
        try setModified(fixed, file: fixture)
        let before = try facts(fixture)
        let phases = TurnPhaseCenter()
        let first = try await read(root: root, native: native, tag: "first", human: "Read the synthetic file.",
                                   prior: [], phases: phases)
        #expect(first.output == oldText && first.kind == .observed)

        // Deliberately bypass the app's mutation ledger like an external editor.
        // Write the existing inode in place and restore the old exact mtime.
        try overwriteInPlace(newText, file: fixture, modified: fixed)
        let after = try facts(fixture)
        #expect(before == after)
        #expect(after.size == UInt64(newText.utf8.count))
        let second = try await read(root: root, native: native, tag: "continued", human: "Continue.",
                                    prior: [first.turn], phases: phases)
        #expect(second.output == newText && second.kind == .observed)
        #expect(second.receipt != first.receipt)
        #expect(second.receipt.callKeySHA256 == first.receipt.callKeySHA256)
        #expect(second.transmittedHistory.contains { $0.content.contains(oldText) })
        #expect(second.transmittedHistory.last?.content == "Continue.")

        // No mutation at all: a new explicit human read is still a new action.
        // Identical receipt digest is not evidence of a cached replay.
        let third = try await read(root: root, native: native, tag: "fresh", human: "Read the file again now.",
                                   prior: [first.turn, second.turn], phases: phases)
        let unchanged = try facts(fixture)
        #expect(after == unchanged)
        #expect(third.output == newText && third.kind == .observed)
        #expect(third.receipt == second.receipt)
        #expect(third.transmittedHistory.contains { $0.content.contains(oldText) })
        #expect(third.transmittedHistory.contains { $0.content.contains(newText) })
        #expect(third.transmittedHistory.last?.content == "Read the file again now.")
        #expect(Set([first.turn.owner.attemptID, second.turn.owner.attemptID, third.turn.owner.attemptID]).count == 3)
    }

    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("mycoder-mutable-file-proof-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        return root
    }

    private func setModified(_ date: Date, file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private func facts(_ file: URL) throws -> FileFacts {
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let inode = try #require(attrs[.systemFileNumber] as? NSNumber)
        let device = try #require(attrs[.systemNumber] as? NSNumber)
        let size = try #require(attrs[.size] as? NSNumber)
        let modified = try #require(attrs[.modificationDate] as? Date)
        return .init(inode: inode.uint64Value, device: device.uint64Value, size: size.uint64Value, modified: modified)
    }

    private func overwriteInPlace(_ text: String, file: URL, modified: Date) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
        try handle.synchronize()
        try handle.close()
        try setModified(modified, file: file)
    }

    private func callRound(tag: String, native: Bool) throws -> [TransportEvent] {
        if native {
            return [.toolCall(.init(id: tag + "-read", name: "read_file",
                                     arguments: NativeToolCall.jsonArguments(["path": "fixture.txt"]))),
                    .finish(reason: "tool_calls")]
        }
        let text = "<read_file>path=fixture.txt</read_file>"
        let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
        try #require(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.argumentSource == .emulated && call.name == "read_file")
        #expect(call.emulatedArguments() == ["path": "fixture.txt"])
        return [.text(text)] + calls.map(TransportEvent.toolCall) + [.finish(reason: "stop")]
    }

    private func read(root: URL, native: Bool, tag: String, human: String, prior: [Wire.Turn],
                      phases: TurnPhaseCenter) async throws -> RecordedRead {
        let session = Self.session
        let assistantID = tag + "-a"
        let userID = tag + "-u"
        let user = Wire.CurrentUser(sessionID: session, rowID: userID, content: .init(human))
        let owner = Wire.Owner(sessionID: session, userID: userID, assistantID: assistantID, attemptID: UUID())
        let turn = phases.begin(sessionID: session, assistantID: assistantID)
        let presenter = Presenter()
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges,
            homeDirectory: root, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        // Match ordinary DirectOpenAI: a new runtime cache per human turn.
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(),
            presenter: presenter, assistantID: assistantID, sessionID: session, projectRoot: root.path,
            agentMode: .build, accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let adapters = runtime.engineAdapters(capturePhysicalReadEvidence: true)
        let transport = FixtureTransport([try callRound(tag: tag, native: native),
                                          [.text("Synthetic final answer."), .finish(reason: "stop")]])
        let engine = TurnEngine(transport: transport, executor: adapters.executor, approvals: adapters.approvals)
        let checkpoints = Mutex<[OrdinaryWireTurnCapture.Checkpoint]>([])
        let capture = OrdinaryWireTurnCapture(owner: owner, currentUser: user,
            checkpoint: { step in checkpoints.withLock { $0.append(step) } })
        let prepared = try Wire.project(prior.map { .recorded($0) }, currentUser: user,
                                       systemPrompt: "SYNTHETIC_FIXED_SYSTEM", dialect: native ? .native : .text)
        let messages = prepared.map(\.message)
        let request = TurnRequest(messages: messages, model: "synthetic", toolMessageStyle: native ? .native : .text)
        try #require(phases.move(to: .requesting, for: turn))
        let outcome = try await engine.run(request, historyCapture: capture) { _ in }
        #expect(outcome == .finalAnswer)
        try #require(phases.move(to: .finished, for: turn))
        #expect(presenter.requests == 0)
        let saved = try #require(checkpoints.withLock { $0.last })
        #expect(saved.turn.owner.attemptID == owner.attemptID && saved.turn.state == .completed)
        let requests = await transport.requests
        try #require(requests.count == 2)
        #expect(requests[0] == messages)
        let read = try requireOneRead(saved.turn)
        #expect(requests[1].last?.content.contains(read.output) == true)
        return .init(turn: saved.turn, kind: read.kind, output: read.output,
                     receipt: read.receipt, transmittedHistory: requests[0])
    }

    private func requireOneRead(_ turn: Wire.Turn) throws -> (kind: Wire.ResultKind, output: String,
                                                             receipt: OrdinaryPhysicalReadReceipt) {
        var reads: [(Wire.ResultKind, String, OrdinaryPhysicalReadReceipt)] = []
        for stamped in turn.events {
            switch stamped.event {
            case .native(let batch):
                #expect(batch.wireWasAppended)
                for result in batch.results {
                    let call = try #require(batch.calls.first { $0.id == result.callID })
                    let text = try #require(result.wireText)
                    let proof = try #require(result.physicalRead)
                    #expect(proof.matches(call: call.nativeCall, returnedText: text))
                    reads.append((result.kind, text, proof))
                }
            case .emulated(let batch):
                for result in batch.observations {
                    let name = try #require(result.name)
                    let args = try #require(result.recordedArguments)
                    let text = try #require(result.recordedResult)
                    let proof = try #require(result.physicalRead)
                    let call = NativeToolCall(name: name, arguments: args, argumentSource: .emulated)
                    #expect(proof.matches(call: call, returnedText: text))
                    reads.append((try #require(result.resultKind), text, proof))
                }
            default: break
            }
        }
        try #require(reads.count == 1)
        return reads[0]
    }
}
