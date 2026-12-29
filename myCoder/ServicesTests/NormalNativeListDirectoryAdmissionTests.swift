import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Native list_dir typed argument admission")
struct NormalNativeListDirectoryAdmissionTests {
    private enum FixtureFailure: Error { case unexpectedRequest }

    private actor ScriptedTransport: ChatTransport {
        private var rounds: [[TransportEvent]]
        private var requestedLastContent: [String?] = []

        init(_ rounds: [[TransportEvent]]) { self.rounds = rounds }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !rounds.isEmpty else { throw FixtureFailure.unexpectedRequest }
            requestedLastContent.append(request.messages.last?.content)
            let events = rounds.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }

        func received() -> [String?] { requestedLastContent }
    }

    private actor Recorder: TurnToolExecuting, TurnApprovalGate {
        private var approvals: [WebToolCall] = []
        private var executions: [WebToolCall] = []
        private var sourceChecks: [WebToolCall] = []
        private var events: [TurnEvent] = []

        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            approvals.append(WebToolCall(name: tool, arguments: arguments))
            return .allow
        }

        func execute(_ call: WebToolCall) async -> String {
            executions.append(call)
            return "SYNTHETIC_DIRECTORY_RESULT"
        }

        func externalSource(of call: WebToolCall) async -> String? {
            sourceChecks.append(call)
            return nil
        }

        func receive(_ event: TurnEvent) { events.append(event) }

        func observed() -> ([WebToolCall], [WebToolCall], [WebToolCall], [TurnEvent]) {
            (approvals, executions, sourceChecks, events)
        }
    }

    @Test("Explicit invalid local path refuses the batch before source lookup, approval or execution", arguments: [
        #"{"path":null}"#, #"{"path":true}"#, #"{"path":7}"#, #"{"path":[]}"#, #"{"path":{}}"#,
        #"{"path":""}"#, #"{"path":"fixture\u0000tail"}"#, #"{"folder":null}"#,
        #"{"FILE-PATH":false}"#, #"{"path":"fixture","directory":false}"#,
        #"{"path":null,"path":"valid"}"#, #"{"path":"valid","path":null}"#,
        #"{"path":"e\u0301","path":"é"}"#, #"{"path":"same","path":"same"}"#,
        #"{"path":"a","p\u0061th":"b"}"#, #"{"path":"a","PATH":"a"}"#,
    ])
    func refusesInvalidTypedPath(arguments: String) async throws {
        let invalid = NativeToolCall(id: "invalid", name: "LS", arguments: arguments)
        let sibling = NativeToolCall(id: "sibling", name: "list_dir", arguments: "{}")
        let (completion, recorder, requests) = try await run([invalid, sibling])
        let (approvals, executions, sourceChecks, events) = await recorder.observed()
        #expect(completion == .finalAnswer)
        #expect(approvals.isEmpty)
        #expect(executions.isEmpty)
        #expect(sourceChecks.isEmpty)
        let hasToolEvent = events.contains { event in
            switch event {
            case .toolStarted, .toolFinished: return true
            default: return false
            }
        }
        #expect(!hasToolEvent)
        #expect(requests.count == 2)
        #expect((requests.last ?? nil) ==
                "Your tool call JSON was incomplete. Nothing was executed. Re-emit the COMPLETE call with valid arguments.")
    }

    @Test("An omitted path or exact literal string still has one normal approval and execution", arguments: [
        nil, ".", " ", "โฟลเดอร์ с пробелом 🐾", "\"/synthetic/a dir\"", "Cafe\u{301} 'quoted'",
    ] as [String?])
    func preservesOmissionAndExactLiteralPath(path: String?) async throws {
        let values = path.map { ["path": $0] } ?? [:]
        let call = NativeToolCall(id: "valid", name: "list_dir",
                                  arguments: NativeToolCall.jsonArguments(values))
        let (completion, recorder, requests) = try await run([call])
        let (approvals, executions, _, events) = await recorder.observed()
        #expect(completion == .finalAnswer)
        #expect(approvals.count == 1)
        #expect(executions.count == 1)
        let expected = path.map { Data($0.utf8) }
        let approved = approvals.first?.arguments["path"]
        let executed = executions.first?.arguments["path"]
        #expect(approved.map { Data($0.utf8) } == expected)
        #expect(executed.map { Data($0.utf8) } == expected)
        #expect(events.contains(.toolFinished(tool: "list_dir", callID: "valid",
                                             result: "SYNTHETIC_DIRECTORY_RESULT")))
        #expect(requests.count == 2)
    }

    @Test("Local path admission applies to emulated list_dir, not native MCP or shell")
    func unrelatedProtocolsAreUnchanged() {
        let arguments = #"{"path":null}"#
        #expect(!IncompleteToolCallLogic.hasInvalidArguments(
            NativeToolCall(name: "mcp__fixture__list_dir", arguments: arguments)))
        #expect(!IncompleteToolCallLogic.hasInvalidArguments(
            NativeToolCall(name: "run_command", arguments: arguments)))
        #expect(IncompleteToolCallLogic.hasInvalidArguments(
            NativeToolCall(name: "list_dir", arguments: #"{"path":""}"#, argumentSource: .emulated)))
    }

    private func run(_ calls: [NativeToolCall]) async throws
        -> (TurnEngine.Completion, Recorder, [String?]) {
        let transport = ScriptedTransport([
            calls.map { .toolCall($0) } + [.finish(reason: "tool_calls")],
            [.text("Synthetic response."), .finish(reason: "stop")],
        ])
        let recorder = Recorder()
        let engine = TurnEngine(transport: transport, executor: recorder, approvals: recorder)
        let result = try await engine.run(
            TurnRequest(messages: [], model: "fixture", toolMessageStyle: .native), maxIterations: 2
        ) { await recorder.receive($0) }
        return (result, recorder, await transport.received())
    }
}
