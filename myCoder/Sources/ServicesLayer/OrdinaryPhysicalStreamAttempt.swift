import Foundation
import MyCoderCore

/// Local terminal refusal. Never let rotation retry an exhausted compaction
/// or issue an unrelated generic trim. The UI reports an honest failed turn.
package struct OrdinaryCompactionInterrupted: LocalizedError, Equatable, Sendable {
    package init() {}
    package var errorDescription: String? {
        "The ordinary context could not be safely compacted and continued. The saved conversation was not changed."
    }
}

/// An unsupported physical request/dialect is terminal, not an excuse to
/// resend arbitrary changed history or loop forever on the same HTTP 400.
package struct OrdinaryUnsupportedWireRoute: LocalizedError, Equatable, Sendable {
    package let status: Int
    package init(status: Int) { self.status = status }
    package var errorDescription: String? {
        "The provider refused this ordinary request (HTTP \(status)). The conversation was retained; choose a compatible provider/model."
    }
}

/// One actual single streaming or completion POST. The immutable body is checked after
/// quota/route authorization, immediately before the physical transport. Only
/// complete raw HTTP rejection bytes may enter the context classifier.
@MainActor
package final class OrdinaryPhysicalStreamAttempt {
    typealias Classifier = OrdinaryContextOverflowClassifier
    private let source: OrdinaryCompactionRecovery.Scope
    private let expectedBody: Data
    private let endpoint: Data
    private let permit: OrdinaryCompactionPostPermit?
    nonisolated let diagnosticDispatchReason: OrdinaryAttemptDiagnostics.DispatchReason?
    private var claimed = false
    private var invalidated = false
    private var failure: OrdinaryDirectCompactionHook.FailureCapture?
    private var actualStatus: Int?
    private(set) var verifiedResponse: OrdinaryCompactionPhysicalEvidence.Response?

    init(source: OrdinaryCompactionRecovery.Scope, expectedBody: Data, endpoint: Data,
         permit: OrdinaryCompactionPostPermit? = nil,
         diagnosticDispatchReason: OrdinaryAttemptDiagnostics.DispatchReason? = nil) {
        self.source = source
        self.expectedBody = expectedBody
        self.endpoint = endpoint
        self.permit = permit
        self.diagnosticDispatchReason = diagnosticDispatchReason
    }

    var wasClaimed: Bool { claimed }
    var capturedFailure: OrdinaryDirectCompactionHook.FailureCapture? { failure }
    var rejectedHTTPStatus: Int? {
        guard let failure, case .httpResponse(let response) = failure.observation else { return nil }
        return response.status
    }

    /// - Input: actual serialized body, URL and optional live host authorization.
    /// - Output: one exact admission, or terminal refusal before network.
    /// - What: reject changed body/endpoint or a nested streaming continuation.
    /// - Dependencies: exact immutable request, route authorization and recovery permit.
    func claim(actualBody: Data, url: URL?,
               authorizeDispatch: DirectRequestDispatch.Authorization? = nil) throws {
        try Task.checkCancellation()
        guard !claimed, !invalidated else { throw OrdinaryCompactionInterrupted() }
        guard actualBody == expectedBody, let url, Data(url.absoluteString.utf8) == endpoint else {
            invalidated = true
            permit?.revoke()
            throw OrdinaryCompactionInterrupted()
        }
        // Final owner/route authorization and the one-shot claim must
        // share this MainActor segment; a separate awaited check can
        // otherwise authorize a scene which no longer owns this claim.
        try authorizeDispatch?()
        try Task.checkCancellation()
        if let permit {
            do { try permit.claim(actualBody: actualBody) }
            catch {
                invalidated = true
                throw error
            }
        }
        claimed = true
    }

    /// - Input: actual response status from the claimed physical transport.
    /// - Output: one factual status observation.
    /// - What: unclaimed or invalidated requests cannot manufacture a response.
    /// - Dependencies: physical one-POST claim.
    func observeHTTPStatus(_ status: Int) {
        guard claimed, !invalidated, actualStatus == nil, (100...599).contains(status) else { return }
        actualStatus = status
    }

    /// - Input: fully read direct completion body and actual decoded result.
    /// - Output: one paired verified response only if the strict raw validator passes.
    /// - What: reject malformed/unconfirmed data, before any durable acceptance.
    /// - Dependencies: actual HTTP status and OrdinaryCompactionTerminalVerifier.
    func observeCompletedResponse(raw body: Data, result: DirectChatResult) {
        guard permit != nil, let status = actualStatus, result.reportedProviderError == nil,
              result.wireEvidence == .cleanTerminal else { return }
        let terminal = OrdinaryCompactionTerminalVerifier.verifyCompletion(body: body, status: status,
            finishReason: result.finishReason, text: result.content, nativeCalls: result.toolCalls,
            nativeProgress: result.nativeToolProgressObserved)
        attach(terminal)
    }

    /// - Input: actual completed read, raw stream payloads (or plain JSON fallback) and result.
    /// - Output: matched verified terminal independent of visible text.
    /// - What: reject reconnect/EOF/error/malformed/incomplete-native evidence;
    ///   native-only complete call is accepted even with empty visible text.
    /// - Dependencies: raw accumulator evidence before presentation normalization.
    func observeCompletedStream(result: DirectChatResult, plain: String?, complete: Bool) {
        guard permit != nil, complete, let status = actualStatus,
              result.reportedProviderError == nil, result.wireEvidence == .cleanTerminal else { return }
        if let plain {
            observeCompletedResponse(raw: Data(plain.utf8), result: result)
            return
        }
        let terminal = OrdinaryCompactionTerminalVerifier.verifySSE(payloads: result.rawEvents, status: status,
            finishReason: result.finishReason, text: result.content, nativeCalls: result.toolCalls,
            nativeProgress: result.nativeToolProgressObserved)
        attach(terminal)
    }

    /// - Input: raw parser's strict terminal receipt.
    /// - Output: paired physical response only for the same existing claimed permit.
    /// - What: never manufacture a response from a preclaim or unproved result.
    /// - Dependencies: permit, verified raw terminal.
    private func attach(_ terminal: OrdinaryCompactionVerifiedTerminal?) {
        guard claimed, !invalidated, failure == nil, verifiedResponse == nil,
              let terminal, let permit else { return }
        do {
            try permit.confirmVerifiedResponse(terminal)
            verifiedResponse = permit.physicalResponse
        } catch {
            // The actual response is not reclassified as success on stale admission.
            invalidated = true
        }
    }

    /// - Input: complete physical non-2xx HTTP response, before Retry-After is appended.
    /// - Output: bounded same-owner observation and optional positive context receipt.
    /// - What: only a claimed raw HTTP attempt can record evidence; no model payload
    ///   is read from the non-2xx path. Oversized error bytes are unproven.
    /// - Dependencies: exact source body and classifier.
    @discardableResult
    func observeHTTPFailure(status: Int, rawBody: Data) -> Classifier.Receipt? {
        guard claimed, !invalidated, actualStatus == status, failure == nil,
              !(200..<300).contains(status) else { return nil }
        let body: Classifier.Body = rawBody.count <= 65_536 ? .complete(rawBody) : .incomplete
        let observation = Classifier.Observation.httpResponse(.init(
            owner: source.owner, api: .openAICompatibleChatCompletions, status: status, body: body,
            payloadState: .noAcceptedModelPayload))
        failure = .init(owner: source.owner, postedBody: expectedBody, observation: observation)
        return Classifier.classify(observation, currentOwner: source.owner)
    }
}
