import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Only a completed provider answer grants a presentation receipt")
struct TurnEngineFinalAnswerTests {
    private enum FixtureFailure: Error { case disconnected }

    private actor Transport: ChatTransport {
        var responses: [[TransportEvent]]
        let failure: FixtureFailure?

        init(_ responses: [[TransportEvent]], failure: FixtureFailure? = nil) {
            self.responses = responses
            self.failure = failure
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            guard !responses.isEmpty else { throw FixtureFailure.disconnected }
            let events = responses.removeFirst()
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish(throwing: failure)
            }
        }
    }

    private struct NeverExecute: TurnToolExecuting {
        func execute(_ call: WebToolCall) async -> String {
            Issue.record("This presentation fixture must not execute a tool.")
            return ""
        }
    }

    private struct Deny: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            .deny(reason: "fixture does not execute tools")
        }
    }

    private actor Observed {
        var events: [TurnEvent] = []
        func receive(_ event: TurnEvent) { events.append(event) }
    }

    @Test(arguments: ["stop", nil] as [String?])
    func plainAnswerHasAReceiptWithExplicitStopOrReasonlessDone(reason: String?) async throws {
        let result = try await perform([[.text("Ещё одна строка 🐾"), .finish(reason: reason)]])
        #expect(result.0 == .finalAnswer)
        #expect(result.1.last == .finished(finishReason: reason))
    }

    @Test(arguments: ["content_filter", "tool_calls", "function_call", "vendor-unrecognized"])
    func unconfirmedReasonsNeverBecomeAnAnswer(reason: String) async throws {
        let result = try await perform([[.text("Visible but unconfirmed"), .finish(reason: reason)]])
        #expect(result.0 == .noFinalAnswer)
        #expect(result.1.last == .finished(finishReason: reason))
    }

    @Test func eofWithoutTerminalAndReasoningOrBlankPayloadAreNotAnswers() async throws {
        let eof = try await perform([[.text("partial prose")]])
        let reasoning = try await perform([[.reasoning("reasoning only"), .finish(reason: nil)]])
        let blank = try await perform([[.text(" \t\n"), .finish(reason: "stop")]])
        #expect(eof.0 == .noFinalAnswer)
        #expect(reasoning.0 == .noFinalAnswer)
        #expect(blank.0 == .noFinalAnswer)
        #expect(eof.1.last == .finished(finishReason: nil))
    }

    @Test func toolOnlyAndIncompleteNativeOrTextToolRoundsAreNotAnswers() async throws {
        let native = NativeToolCall(id: "fixture", name: "read_file", arguments: #"{"path":"synthetic"}"#)
        let invalid = NativeToolCall(id: "fixture", name: "read_file", arguments: "{")
        let tools = try await perform([[.toolCall(native), .finish(reason: "tool_calls")]])
        let brokenNative = try await perform([[.toolCall(invalid), .finish(reason: nil)]])
        let brokenText = try await perform([[.text("Before the tool\n```tool\n{bad}\n```"), .finish(reason: "stop")]])
        let openFence = try await perform([[.text("Before the tool\n```tool\n"), .finish(reason: "stop")]])
        #expect(tools.0 == .noFinalAnswer)
        #expect(tools.1.last == .finished(finishReason: "iteration limit"))
        #expect(brokenNative.0 == .noFinalAnswer)
        #expect(brokenNative.1.last == .finished(finishReason: "incomplete tool JSON"))
        #expect(brokenText.0 == .noFinalAnswer)
        #expect(openFence.0 == .noFinalAnswer)
    }

    @Test func unresolvedToolCardsAndOnlySanitizedStatusAreNotAnAnswer() async throws {
        let card = StreamingToolCard(toolName: "read_file", target: nil, bytes: 4,
                                     elapsed: 0, preview: "", truncatedByLimit: false)
        let unresolved = try await perform([[.text("Before the tool"), .toolProgress([card]), .finish(reason: "stop")]])
        let status = try await perform([[.text("⏳ Running tools..."), .finish(reason: "stop")]])
        #expect(unresolved.0 == .noFinalAnswer)
        #expect(unresolved.1.contains(.toolProgress([])))
        #expect(status.0 == .noFinalAnswer)
    }

    @Test func outputLimitCompletionDoesNotClaimAnAnswerEvenWithProse() async throws {
        let result = try await perform([
            [.text("Beginning"), .finish(reason: "length")],
            [.text("Still cut"), .finish(reason: "length")]
        ], maxIterations: 2)
        #expect(result.0 == .noFinalAnswer)
        #expect(result.1.contains(.outputLimitWarning))
        #expect(result.1.last == .finished(finishReason: "length"))
    }

    @Test func previousRoundTextIsNeverCreditedToAnEmptyLastRound() async throws {
        let native = NativeToolCall(id: "fixture", name: "read_file", arguments: #"{"path":"synthetic"}"#)
        let first: [TransportEvent] = [.text("Previous round only"), .toolCall(native), .finish(reason: "tool_calls")]
        let empty = try await perform([first, [.finish(reason: "stop")]], maxIterations: 2)
        let answer = try await perform([first, [.text("Final native response"), .finish(reason: "stop")]], maxIterations: 2)
        #expect(empty.0 == .noFinalAnswer)
        #expect(answer.0 == .finalAnswer)
        #expect(answer.1.contains(.toolFinished(tool: "read_file", callID: "fixture", result: "fixture does not execute tools")))
    }

    @Test func streamErrorWithBufferedTextAndCancelledTerminalGrantNoAnswer() async throws {
        let disconnected = TurnEngine(transport: Transport([[.text("partial")]], failure: .disconnected),
                                      executor: NeverExecute(), approvals: Deny())
        await #expect(throws: FixtureFailure.disconnected) {
            try await disconnected.run(TurnRequest(messages: [], model: "fixture")) { _ in }
        }
        let engine = TurnEngine(transport: Transport([[.text("after stop"), .finish(reason: "stop")]]),
                                executor: NeverExecute(), approvals: Deny())
        let task = Task {
            try await engine.run(TurnRequest(messages: [], model: "fixture")) { event in
                if case .finished = event { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        #expect(try await task.value == .noFinalAnswer)
    }

    private func perform(_ rounds: [[TransportEvent]], maxIterations: Int = 1) async throws
        -> (TurnEngine.Completion, [TurnEvent]) {
        let observed = Observed()
        let engine = TurnEngine(transport: Transport(rounds), executor: NeverExecute(), approvals: Deny())
        let completion = try await engine.run(TurnRequest(messages: [], model: "fixture", toolMessageStyle: .native),
                                              maxIterations: maxIterations) { await observed.receive($0) }
        return (completion, await observed.events)
    }
}
