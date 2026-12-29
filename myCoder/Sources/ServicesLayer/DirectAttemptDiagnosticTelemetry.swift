import Foundation
import MyCoderCore

/// Content-free observation of actual physical Direct requests. These facts
/// have no influence on admission, provider health, compaction or retries.
enum DirectAttemptDiagnosticTelemetry {
    typealias D = OrdinaryAttemptDiagnostics

    struct Observation: Sendable {
        let terminal: D.Terminal
        var providerFinish: String?
        var done = false
        var status: Int?
        var failure: D.Failure?
        var usage = D.Usage(promptTokens: nil, completionTokens: nil)
    }

    /// - Input: the real thrown transport error.
    /// - Output: fixed cause only, never its prose, URL or userInfo.
    /// - What: distinguish Foundation connection/timeout/cancel from other failures.
    /// - Dependencies: URLError and DirectChatError.
    static func failure(for error: Error) -> D.Failure {
        if error is CancellationError { return .cancelled }
        if let error = error as? URLError { return .urlSession(code: error.code.rawValue) }
        if let direct = error as? DirectChatError {
            switch direct {
            case .transport: return .urlSession(code: nil)
            case .decode: return .decodeFailed
            case .emptyResponse: return .emptyResponse
            case .provider: return .providerError
            // HTTP status from this typed error is not necessarily a wire status.
            // The actual HTTP observation is recorded separately before any host suffix.
            case .http, .quotaBlocked: return .other
            }
        }
        return .other
    }

    /// - Input: actual response tuple, or nil from the completion transport.
    /// - Output: typed physical outcome containing only reported numeric and finite fields.
    /// - What: classify a received HTTP response/body, never infer an error code for a dropped completion.
    /// - Dependencies: ChatCompletionChunk, ProviderResponseValidationLogic.
    static func completion(status: Int?, data: Data?, cancelled: Bool = false) -> Observation {
        guard let status else {
            return Observation(terminal: cancelled ? .interrupted : .failed,
                               failure: cancelled ? .cancelled : .urlSession(code: nil))
        }
        guard (200..<300).contains(status) else {
            let body = data.flatMap { $0.count <= 128 ? String(data: $0, encoding: .utf8) : nil }
            return Observation(terminal: .failed, status: status, failure: .http(status: status, body: body))
        }
        guard let data, let chunk = try? ChatCompletionChunk.decode(data) else {
            return Observation(terminal: .failed, status: status, failure: .decodeFailed)
        }
        let finish = chunk.choices.first?.finishReason ?? chunk.doneReason
        guard chunk.error == nil else {
            return Observation(terminal: .failed, providerFinish: finish, status: status, failure: .providerError)
        }
        let choice = chunk.choices.first?.message
        let reply = choice ?? chunk.message
        let content = choice?.text ?? chunk.message?.text
        let usable = ProviderResponseValidationLogic.hasVisibleContent(content ?? "")
            || (reply?.toolCalls.contains { $0.name?.isEmpty == false } ?? false)
        // Match DirectChatClient.failure(forUnparsedBody:): valid JSON alone
        // is not a parsed assistant response; only present blank text is empty.
        let failure: D.Failure? = usable ? nil : (content == nil ? .decodeFailed : .emptyResponse)
        return Observation(terminal: usable ? .response : .failed, providerFinish: finish, status: status,
                           failure: failure,
                           usage: chunk.usage?.ordinaryAttemptUsage ?? .init(promptTokens: nil, completionTokens: nil))
    }

    /// - Input: one SSE response box and actual HTTP/reader completion evidence.
    /// - Output: fixed receipt for this invocation only, with no inferred terminal on EOF.
    /// - What: distinguish intentional reconnect/cancel, wire errors, empty response and clean terminal.
    /// - Dependencies: StreamAttemptBox and OrdinaryAttemptDiagnostics.
    static func stream(box: StreamAttemptBox, status: Int?, failure: D.Failure?,
                       readCompleted: Bool, cancelled: Bool) -> Observation {
        let evidence = box.ordinaryDiagnosticEvidence
        let finish = box.finishReason
        let done = box.sawDone
        if box.reconnectRequested {
            return Observation(terminal: .interrupted, providerFinish: finish, done: done, status: status,
                               failure: .reconnectRequested, usage: evidence.usage)
        }
        if !readCompleted {
            return Observation(terminal: status != nil || cancelled ? .interrupted : .failed,
                               providerFinish: finish, done: done, status: status,
                               failure: cancelled ? .cancelled : (failure ?? .unexpectedEOF), usage: evidence.usage)
        }
        if let failure {
            return Observation(terminal: .failed, providerFinish: finish, done: done, status: status,
                               failure: failure, usage: evidence.usage)
        }
        if let plain = evidence.plain, !plain.isEmpty {
            // A gateway may deliberately return a complete non-stream JSON body.
            if let data = plain.data(using: .utf8) { return completion(status: status, data: data) }
        }
        if box.streamError != nil {
            return Observation(terminal: .failed, providerFinish: finish, done: done, status: status,
                               failure: .providerError, usage: evidence.usage)
        }
        if done || finish != nil {
            return Observation(terminal: box.isEmpty ? .failed : .response, providerFinish: finish,
                               done: done, status: status, failure: box.isEmpty ? .emptyResponse : nil,
                               usage: evidence.usage)
        }
        return Observation(terminal: .interrupted, providerFinish: finish, done: done, status: status,
                           failure: .unexpectedEOF, usage: evidence.usage)
    }

    /// - Input: actual attempt observation, immutable request counts and local UUID.
    /// - Output: one safe metadata line through the existing diagnostics sink.
    /// - What: log only physical request evidence; capacity estimates stay unreported.
    /// - Dependencies: OrdinaryAttemptDiagnostics.Snapshot, StreamDiagnostics.Sink.
    static func log(_ receipt: Observation, facts: D.RequestFacts, id: UUID,
                    transport: D.Transport, dispatchReason: D.DispatchReason?, sink: StreamDiagnostics.Sink) {
        let snapshot = D.Snapshot(terminal: receipt.terminal, providerFinishValue: receipt.providerFinish,
            doneMarkerObserved: receipt.done, failure: receipt.failure, sentMaxOutputTokens: facts.sentMaxOutputTokens,
            usage: receipt.usage, wireBodyBytes: facts.wireBodyBytes, systemInstructionBytes: facts.systemInstructionBytes,
            localAttemptID: id, transport: transport, dispatchReason: dispatchReason, observedHTTPStatus: receipt.status)
        sink.log("[ATTEMPT] " + snapshot.metadataLine)
    }
}
