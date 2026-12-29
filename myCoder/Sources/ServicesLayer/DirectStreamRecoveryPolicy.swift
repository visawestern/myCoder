import Foundation
import MyCoderCore

/// Local incomplete-response boundary, not a provider availability diagnosis.
/// The outer retry and rotation loops must not resend this interrupted tool work.
package struct DirectStreamContinuationRefused: LocalizedError, Equatable, Sendable {
    package init() {}

    package var errorDescription: String? {
        "An unfinished tool response was interrupted. Automatic retry stopped without executing any call from that response."
    }
}

/// A plain partial agent reply without trustworthy completion is preserved,
/// not promoted to a successful answer or implicitly replayed.
package struct DirectStreamPartialReplyInterrupted: LocalizedError, Equatable, Sendable {
    package init() {}

    package var errorDescription: String? {
        L.t("Connection ended before the reply was confirmed. Partial response retained; retry explicitly.")
    }
}

/// Pure transport admission: preserves clean length continuation and ordinary
/// connection/loading retries with no progress. No executor is consulted.
package enum DirectStreamRecoveryPolicy {
    /// - Input: one decoded SSE or JSON-fallback frame.
    /// - Output: true when any decoded native call fragment was supplied.
    /// - What: observe before filtering names, indexes or full-message snapshots.
    /// - Dependencies: ChatCompletionChunk.
    static func observedNativeToolProgress(in chunk: ChatCompletionChunk) -> Bool {
        if chunk.message?.toolCalls.isEmpty == false { return true }
        return chunk.choices.contains { choice in
            choice.delta?.toolCalls.isEmpty == false || choice.message?.toolCalls.isEmpty == false
        }
    }

    /// - Input: a parsed response, which may carry evidence without a usable payload.
    /// - Output: true for the same non-empty fallback shape previously accepted.
    /// - What: diagnostic-only results must never become ordinary completions.
    /// - Dependencies: ProviderResponseValidationLogic.
    static func hasUsablePayload(_ part: DirectChatResult) -> Bool {
        !part.toolCalls.isEmpty || ProviderResponseValidationLogic.hasVisibleContent(part.content)
    }

    /// - Input: this physical response and the execution-capable route flag.
    /// - Output: true if rejecting the native fragments would otherwise lead to an empty retry.
    /// - What: stop without promoting an incomplete name or invalid index, even before EOF logic.
    /// - Dependencies: hasUsablePayload.
    static func refusesEmptyToolRetry(requiresValidToolStream: Bool, part: DirectChatResult) -> Bool {
        requiresValidToolStream && part.nativeToolProgressObserved && !hasUsablePayload(part)
    }

    /// - Input: the current physical response (not previously confirmed length fragments).
    /// - Output: true if plain partial execution-capable reply cannot be replayed safely.
    /// - What: preserve nonempty text/reasoning when terminal evidence is absent or interrupted.
    /// - Dependencies: DirectChatResult.
    static func refusesPartialReplyRetry(
        requiresValidToolStream: Bool, part: DirectChatResult, terminal: Bool,
        readCompletedNormally: Bool, reconnectRequested: Bool
    ) -> Bool {
        requiresValidToolStream && (!terminal || !readCompletedNormally || reconnectRequested)
            && (!part.content.isEmpty || !(part.reasoning ?? "").isEmpty)
    }

    /// - Input: current response evidence, transport completion and execution-capable route flag.
    /// - Output: true when automatic tool continuation must be refused.
    /// - What: recognizes even nameless native fragments and text tool syntax only on an interrupted read.
    /// - Dependencies: the existing deterministic tool marker and parser checks.
    package static func refusesToolContinuation(
        requiresValidToolStream: Bool, observedNativeToolProgress: Bool,
        accumulatedText: String, terminal: Bool, readCompletedNormally: Bool,
        reconnectRequested: Bool, reportedStreamError: Bool
    ) -> Bool {
        guard requiresValidToolStream,
              !terminal || !readCompletedNormally || reconnectRequested || reportedStreamError else { return false }
        return observedNativeToolProgress
            || WebToolCallRepairLogic.looksLikeToolCallAttempt(accumulatedText)
            || !WebToolProtocolEmulator.parseToolCalls(from: accumulatedText).isEmpty
    }
}
