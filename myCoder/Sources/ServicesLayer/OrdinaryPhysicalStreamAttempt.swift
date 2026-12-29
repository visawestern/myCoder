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
    private var failure: OrdinaryDirectCompactionHook.FailureCapture?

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

    /// - Input: actual serialized bytes and URL used by the single physical POST.
    /// - Output: one exact admission, or terminal refusal before network.
    /// - What: reject changed body/endpoint or a nested streaming continuation.
    /// - Dependencies: exact immutable request and optional recovery permit.
    func claim(actualBody: Data, url: URL?) throws {
        try Task.checkCancellation()
        guard !claimed, actualBody == expectedBody,
              let url, Data(url.absoluteString.utf8) == endpoint else { throw OrdinaryCompactionInterrupted() }
        if let permit { try permit.claim(actualBody: actualBody) }
        claimed = true
    }

    /// - Input: complete physical non-2xx HTTP response, before Retry-After is appended.
    /// - Output: bounded same-owner observation and optional positive context receipt.
    /// - What: only a claimed raw HTTP attempt can record evidence; no model payload
    ///   is read from the non-2xx path. Oversized error bytes are unproven.
    /// - Dependencies: exact source body and classifier.
    @discardableResult
    func observeHTTPFailure(status: Int, rawBody: Data) -> Classifier.Receipt? {
        guard claimed, failure == nil, !(200..<300).contains(status) else { return nil }
        let body: Classifier.Body = rawBody.count <= 65_536 ? .complete(rawBody) : .incomplete
        let observation = Classifier.Observation.httpResponse(.init(
            owner: source.owner, api: .openAICompatibleChatCompletions, status: status, body: body,
            payloadState: .noAcceptedModelPayload))
        failure = .init(owner: source.owner, postedBody: expectedBody, observation: observation)
        return Classifier.classify(observation, currentOwner: source.owner)
    }
}
