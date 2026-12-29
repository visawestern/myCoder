import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Ordinary physical read receipts bind to actual per-call H02 records")
struct OrdinaryPhysicalReadCaptureTests {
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

    private final class Presenter: TurnApprovalPresenter {
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {}
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @Test("Actual native and text read results retain only matching physical observations; provider archive omits receipt", arguments: [true, false])
    func actualRuntimeAcrossStyles(native: Bool) async throws {
        let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(
            "mycoder-ordinary-physical-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                               attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("empty"), withIntermediateDirectories: false)
        try Data("synthetic file contents".utf8).write(to: root.appendingPathComponent("fixture.txt"))
        func round(_ id: String, tool: String, path: String) -> [TransportEvent] {
            if native {
                return [.toolCall(.init(id: id, name: tool, arguments: NativeToolCall.jsonArguments(["path": path]))),
                        .finish(reason: "tool_calls")]
            }
            // The engine consumes normalized tool events, not raw text protocol.
            // Exercise the identical parser used by DirectTransportAttempt.publish.
            let text = "<" + tool + ">path=" + path + "</" + tool + ">"
            let calls = TransportToolCalls.resolve(native: [], content: text, finishReason: "stop")
            #expect(calls.count == 1)
            #expect(calls.first?.name == tool && calls.first?.argumentSource == .emulated)
            #expect(calls.first?.emulatedArguments() == ["path": path])
            return [.text(text)] + calls.map(TransportEvent.toolCall) + [.finish(reason: "stop")]
        }
        let rounds = [round("first", tool: "list_dir", path: "empty"),
                      round("cached", tool: "list_dir", path: "empty"),
                      round("file", tool: "read_file", path: "fixture.txt"),
                      round("missing", tool: "list_dir", path: "missing"),
                      [.text("Done."), .finish(reason: "stop")]]
        let session = "SYNTHETIC_SESSION"
        let user = OrdinaryWireHistory.CurrentUser(sessionID: session, rowID: "u", content: .init("Synthetic."))
        let phases = TurnPhaseCenter()
        let turn = phases.begin(sessionID: session, assistantID: "a")
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .askBeforeChanges,
            homeDirectory: root, services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: root)))
        let runtime = LocalTurnToolRuntime(executor: executor, state: DirectTurnEngineState(), presenter: Presenter(),
            assistantID: "a", sessionID: session, projectRoot: root.path, agentMode: .build,
            accessLevel: { .askBeforeChanges }, phases: phases, turn: turn)
        let adapters = runtime.engineAdapters(capturePhysicalReadEvidence: true)
        let transport = FixtureTransport(rounds)
        let engine = TurnEngine(transport: transport, executor: adapters.executor, approvals: adapters.approvals)
        let checkpoints = Mutex<[OrdinaryWireTurnCapture.Checkpoint]>([])
        let capture = OrdinaryWireTurnCapture(owner: .init(sessionID: session, userID: "u", assistantID: "a", attemptID: UUID()),
            currentUser: user, checkpoint: { checkpoint in checkpoints.withLock { $0.append(checkpoint) } })
        let request = TurnRequest(messages: [.init(role: "user", content: user.content.text)], model: "synthetic",
                                  toolMessageStyle: native ? .native : .text)
        #expect(try await engine.run(request, historyCapture: capture) { _ in } == .finalAnswer)
        let saved = try #require(checkpoints.withLock { $0.last })
        var kinds: [OrdinaryWireHistory.ResultKind] = []
        var proofFlags: [Bool] = []
        for event in saved.turn.events {
            if case .native(let batch) = event.event {
                for result in batch.results {
                    kinds.append(result.kind); proofFlags.append(result.physicalRead != nil)
                    if let receipt = result.physicalRead {
                        let call = try #require(batch.calls.first { $0.id == result.callID })
                        #expect(receipt.matches(call: call.nativeCall, returnedText: result.wireText))
                    }
                }
            }
            if case .emulated(let batch) = event.event {
                for result in batch.observations {
                    kinds.append(try #require(result.resultKind)); proofFlags.append(result.physicalRead != nil)
                    if let receipt = result.physicalRead {
                        let name = try #require(result.name), args = try #require(result.recordedArguments)
                        #expect(receipt.matches(call: .init(name: name, arguments: args, argumentSource: .emulated),
                                                returnedText: result.recordedResult))
                    }
                }
            }
        }
        #expect(kinds == [.observed, .cachedReplay, .observed, .observed])
        #expect(proofFlags == [true, false, true, false])
        let json = String(decoding: try JSONEncoder().encode(saved.turn), as: UTF8.self)
        #expect(json.contains("physicalRead"))
        let archive = try OrdinaryWireHistory.project([.recorded(saved.turn)],
            currentUser: .init(sessionID: session, rowID: "next", content: .init("Next.")),
            systemPrompt: nil, dialect: native ? .text : .native)
        #expect(!archive.contains { $0.message.content.contains("physicalRead") })
    }

    @Test("Typed direct partial interruption is interrupted, not failed")
    func typedPartialInterruption() async throws {
        let session = "synthetic-session"
        let user = OrdinaryWireHistory.CurrentUser(sessionID: session, rowID: "u", content: .init("Synthetic"))
        let checkpoints = Mutex<[OrdinaryWireTurnCapture.Checkpoint]>([])
        let capture = OrdinaryWireTurnCapture(owner: .init(sessionID: session, userID: "u", assistantID: "a", attemptID: UUID()),
            currentUser: user, checkpoint: { checkpoint in checkpoints.withLock { $0.append(checkpoint) } })
        let transport = PartialTransport()
        let tools = NoTools()
        let engine = TurnEngine(transport: transport, executor: tools, approvals: tools)
        do {
            _ = try await engine.run(.init(messages: [.init(role: "user", content: "Synthetic")],
                                          model: "synthetic"), historyCapture: capture) { _ in }
            Issue.record("expected typed partial interruption")
        } catch {
            #expect(error is DirectStreamPartialReplyInterrupted)
        }
        #expect(checkpoints.withLock { $0.last?.turn.state } == .interrupted)
    }

    private struct NoTools: TurnToolExecuting, TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            .deny(reason: "synthetic refusal")
        }
        func execute(_ call: WebToolCall) async -> String { "not executed" }
    }

    private struct PartialTransport: ChatTransport {
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            throw DirectStreamPartialReplyInterrupted()
        }
    }
}
