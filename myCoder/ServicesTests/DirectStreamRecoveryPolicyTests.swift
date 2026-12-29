import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Interrupted tool stream continuation safety")
struct DirectStreamRecoveryPolicyTests {
    @Test("Empty EOF and loading retries retain the existing unlimited policy")
    func plainReconnectRemainsAllowed() {
        #expect(!refuse(native: false, text: "Ordinary partial prose", terminal: false, completed: true))
        #expect(!refuse(native: false, text: "", terminal: false, completed: false))
        #expect(!refuse(native: false, text: "", terminal: false, completed: false, reconnect: true))
        #expect(!refuse(native: false, text: "plain", terminal: false, completed: true, error: true))
        #expect(RequestRetryPolicy.shouldRetry(DirectChatError.emptyResponse, attempt: 1000))
        #expect(RequestRetryPolicy.shouldRetry(URLError(.networkConnectionLost), attempt: 1000))
    }

    @Test("Ordinary partial text or reasoning cannot automatically replay; empty and clean terminal can")
    func plainPartialOrdinaryRetryPolicy() {
        for part in [
            DirectChatResult(content: "partial"),
            DirectChatResult(content: "", reasoning: "partial reasoning"),
            DirectChatResult(content: " "),
        ] {
            #expect(DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: true,
                part: part, terminal: false, readCompletedNormally: true, reconnectRequested: false))
            #expect(DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: true,
                part: part, terminal: true, readCompletedNormally: false, reconnectRequested: false))
            #expect(DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: true,
                part: part, terminal: true, readCompletedNormally: true, reconnectRequested: true))
            #expect(!DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: true,
                part: part, terminal: true, readCompletedNormally: true, reconnectRequested: false))
            #expect(!DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: false,
                part: part, terminal: false, readCompletedNormally: false, reconnectRequested: false))
        }
        #expect(!DirectStreamRecoveryPolicy.refusesPartialReplyRetry(requiresValidToolStream: true,
            part: DirectChatResult(content: ""), terminal: false,
            readCompletedNormally: false, reconnectRequested: false))
        #expect(!RequestRetryPolicy.isRetryable(DirectStreamPartialReplyInterrupted()))
        #expect(!RequestRetryPolicy.shouldRetry(DirectStreamPartialReplyInterrupted(), attempt: 0))
    }

    @Test("Native fragments and text tool progress block interrupted automatic resend")
    func incompleteToolCannotReconnect() {
        #expect(refuse(native: true, text: "", terminal: false, completed: true))
        #expect(refuse(native: true, text: "Partial prose", terminal: false, completed: false))
        #expect(refuse(native: false, text: #"```tool {"name":"read_file"#,
                       terminal: false, completed: true))
        #expect(refuse(native: false, text: #"<tool_call>{"name":"read_file"#,
                       terminal: false, completed: true))
        #expect(refuse(native: true, text: "", terminal: true, completed: false))
        #expect(refuse(native: true, text: "", terminal: true, completed: true, reconnect: true))
        #expect(refuse(native: true, text: "", terminal: true, completed: true, error: true))
        #expect(!RequestRetryPolicy.isRetryable(DirectStreamContinuationRefused()))
        #expect(!RequestRetryPolicy.shouldRetry(DirectStreamContinuationRefused(), attempt: 0))
    }

    @Test("Positive usable output limit and clean terminal remain existing behavior")
    func cleanTerminalAndLengthRemainAllowed() {
        let open = #"```tool {"name":"read_file"#
        #expect(!refuse(native: false, text: open, terminal: true, completed: true))
        #expect(!refuse(native: true, text: "", terminal: true, completed: true))
        #expect(StreamContinuationLogic.shouldContinue(finishReason: "length", response: open, continuationCount: 0))
        #expect(!refuse(native: true, text: open, terminal: false, completed: false, validRequired: false))
    }

    @Test("Nameless native delta is typed progress, never a complete runnable call")
    func namelessActualAccumulator() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"partial","function":{"arguments":"{"}}]}}]}"#)
        let partial = accumulator.result()
        #expect(partial.toolCalls.isEmpty)
        #expect(partial.nativeToolProgressObserved)
        #expect(refuse(native: partial.nativeToolProgressObserved, text: partial.content,
                       terminal: false, completed: true))
        var plain = DirectChatStreamAccumulator()
        _ = plain.ingest(#"data: {"choices":[{"delta":{"content":"hello"}}]}"#)
        #expect(!plain.result().nativeToolProgressObserved)
    }

    @Test("Rejected full snapshots and negative indexes remain sticky but never runnable")
    func rejectedNativeEvidenceBeforeEmptyRetry() {
        let rejected = [
            #"data: {"choices":[{"message":{"tool_calls":[{"id":"missing","function":{"arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":-1,"function":{"name":"read_file","arguments":"{}"}}]}}]}"#,
            #"data: {"message":{"tool_calls":[{"id":"top","function":{"arguments":"{}"}}]}}"#,
        ]
        for frame in rejected {
            // The real box still exposes an empty accumulator, not a runnable call.
            let box = StreamAttemptBox()
            _ = box.ingest(frame, contextBytes: 0)
            _ = box.ingest(#"data: {"choices":[{"delta":{"tool_calls":[]}}]}"#, contextBytes: 0)
            _ = box.ingest("data: [DONE]", contextBytes: 0)
            let part = box.result()
            #expect(box.isEmpty)
            #expect(part.toolCalls.isEmpty)
            #expect(part.nativeToolProgressObserved)
            #expect(DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: true, part: part))
            #expect(!DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: false, part: part))
        }
        let box = StreamAttemptBox()
        _ = box.ingest(#"data: {"choices":[{"delta":{"tool_calls":[]}}]}"#, contextBytes: 0)
        #expect(!box.result().nativeToolProgressObserved)
        #expect(!DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: true, part: box.result()))
    }

    @Test("A later complete native snapshot can still produce the previous clean result")
    func laterCompleteSnapshot() {
        var accumulator = DirectChatStreamAccumulator()
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"tool_calls":[{"id":"pending","function":{"arguments":"{}"}}]}}]}"#)
        _ = accumulator.ingest(#"data: {"choices":[{"message":{"tool_calls":[{"id":"final","function":{"name":"read_file","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#)
        let part = accumulator.result()
        #expect(part.nativeToolProgressObserved)
        #expect(part.toolCalls.map(\.id) == ["final"])
        #expect(!DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: true, part: part))
        #expect(!refuse(native: part.nativeToolProgressObserved, text: part.content, terminal: true, completed: true))
    }

    @Test("JSON stream fallback retains discarded fragments without delivering an empty completion")
    func fallbackEvidenceOnly() throws {
        let raw = #"{"choices":[{"message":{"tool_calls":[{"id":"pending","function":{"arguments":"{}"}}]}}]}"#
        #expect(DirectChatClient.parseResponse(Data(raw.utf8)) == nil)
        let box = StreamAttemptBox()
        _ = box.ingest(raw, contextBytes: 0)
        let part = try #require(box.fallbackResult(contextBytes: 0))
        #expect(box.isEmpty)
        #expect(part.nativeToolProgressObserved)
        #expect(part.toolCalls.isEmpty)
        #expect(!DirectStreamRecoveryPolicy.hasUsablePayload(part))
        #expect(DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: true, part: part))
        #expect(!DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: false, part: part))

        let empty = StreamAttemptBox()
        _ = empty.ingest("{}", contextBytes: 0)
        #expect(empty.fallbackResult(contextBytes: 0) == nil)
    }

    @Test("JSON fallback with a provider error retains evidence but cannot resume the tool response")
    func fallbackNativeError() throws {
        let raw = #"{"choices":[{"message":{"tool_calls":[{"id":"test","function":{"name":"read_file","arguments":"{}"}}]}}],"error":{"message":"fixture"}}"#
        let box = StreamAttemptBox()
        _ = box.ingest(raw, contextBytes: 0)
        let part = try #require(box.fallbackResult(contextBytes: 0))
        #expect(box.streamError == nil) // The fallback parser, rather than SSE, recorded it.
        #expect(part.reportedProviderError?.message == "fixture")
        #expect(DirectStreamRecoveryPolicy.hasUsablePayload(part))
        #expect(part.nativeToolProgressObserved)
        #expect(refuse(native: part.nativeToolProgressObserved, text: part.content, terminal: true,
                       completed: true, error: part.reportedProviderError != nil))

        let clean = StreamAttemptBox()
        _ = clean.ingest(#"{"choices":[{"message":{"content":"answer"}}]}"#, contextBytes: 0)
        let plain = try #require(clean.fallbackResult(contextBytes: 0))
        #expect(DirectStreamRecoveryPolicy.hasUsablePayload(plain))
        #expect(!plain.nativeToolProgressObserved)
        #expect(!DirectStreamRecoveryPolicy.refusesEmptyToolRetry(requiresValidToolStream: true, part: plain))
    }

    @Test("Logical native evidence survives a clean usable length continuation")
    func priorNativeProgressBlocksLaterInterruptedPlainFragment() {
        var first = DirectChatStreamAccumulator()
        _ = first.ingest(#"data: {"choices":[{"delta":{"content":"First fragment","tool_calls":[{"index":0,"id":"partial","function":{"arguments":"{"}}]},"finish_reason":"length"}]}"#)
        let prior = first.result()
        #expect(prior.nativeToolProgressObserved)
        #expect(DirectStreamRecoveryPolicy.hasUsablePayload(prior))
        #expect(prior.toolCalls.isEmpty)
        #expect(!refuse(native: prior.nativeToolProgressObserved, text: prior.content,
                       terminal: true, completed: true))

        var second = DirectChatStreamAccumulator()
        _ = second.ingest(#"data: {"choices":[{"delta":{"content":"later fragment"}}]}"#)
        let current = second.result()
        #expect(!current.nativeToolProgressObserved)
        let combinedNative = prior.nativeToolProgressObserved || current.nativeToolProgressObserved
        let combinedText = StreamContinuationLogic.stitch(existing: prior.content, continuation: current.content)
        #expect(refuse(native: combinedNative, text: combinedText, terminal: false, completed: true))
        #expect(!refuse(native: combinedNative, text: combinedText, terminal: true, completed: true))
    }

    private func refuse(native: Bool, text: String, terminal: Bool, completed: Bool,
                        reconnect: Bool = false, error: Bool = false, validRequired: Bool = true) -> Bool {
        DirectStreamRecoveryPolicy.refusesToolContinuation(requiresValidToolStream: validRequired,
            observedNativeToolProgress: native, accumulatedText: text, terminal: terminal,
            readCompletedNormally: completed, reconnectRequested: reconnect, reportedStreamError: error)
    }
}
