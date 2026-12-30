/// The card or caller must retain its own question identity across replacement.
extension PendingQuestionRequest {
    package enum AnswerRoute: Equatable, Sendable {
        case existing, capturedLocal, stale
    }

    /// - Input: the request ID retained by the answering card or caller, not the latest UI value.
    /// - Output: exact captured local reply, existing legacy path, or stale input.
    /// - What: a captured question never falls through to a server reply or accepts an unbound answer.
    /// - Dependencies: byte-exact request identity.
    package func answerRoute(expectedRequestID: String?) -> AnswerRoute {
        if let expectedRequestID, !requestID.utf8.elementsEqual(expectedRequestID.utf8) { return .stale }
        guard replyOrigin == .capturedLocal else { return .existing }
        return expectedRequestID == nil ? .stale : .capturedLocal
    }
}
