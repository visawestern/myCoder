import Foundation

/// Passive diagnostic evidence for one observed API dispatch. This is not a
/// retry policy, a transport request, an entitlement or a model instruction.
/// No raw provider body, URL, model path, prompt, key or error description is retained.
package enum OrdinaryAttemptDiagnostics {
    package enum Terminal: String, Sendable, Equatable {
        case response
        case interrupted
        case failed
    }

    package enum RetryCause: String, Sendable, Equatable {
        case connection
        case timeout
        case cancelled
        case modelLoading = "model_loading"
        case httpError = "http_error"
        case transportOther = "transport_other"
        case emptyResponse = "empty_response"
        case decodeFailed = "decode_failed"
        case other
    }

    package struct Failure: Sendable, Equatable {
        package let cause: RetryCause
        package let httpStatus: Int?

        private init(cause: RetryCause, httpStatus: Int? = nil) {
            self.cause = cause
            self.httpStatus = httpStatus
        }

        /// - Input: an actual Foundation URL-session error code, not an error description.
        /// - Output: fixed retry evidence, no URL or userInfo.
        /// - What: distinguishes connection failure, timeout and cancellation before errors are converted to prose.
        /// - Dependencies: URLError.Code.
        package static func urlSession(code: Int?) -> Self {
            switch code {
            case URLError.Code.cannotConnectToHost.rawValue,
                 URLError.Code.cannotFindHost.rawValue,
                 URLError.Code.dnsLookupFailed.rawValue,
                 URLError.Code.networkConnectionLost.rawValue,
                 URLError.Code.notConnectedToInternet.rawValue:
                return .init(cause: .connection)
            case URLError.Code.timedOut.rawValue:
                return .init(cause: .timeout)
            case URLError.Code.cancelled.rawValue:
                return .init(cause: .cancelled)
            default:
                return .init(cause: .transportOther)
            }
        }

        /// - Input: actual HTTP status and optional raw body before any host suffix.
        /// - Output: safe status and cause, or unknown status.
        /// - What: only an exact bounded HTTP 503 plain-text loading marker qualifies; no raw body is retained and no substring is treated as evidence.
        /// - Dependencies: bounded UTF-8 inspection and Foundation string normalization.
        package static func http(status: Int, body: String?) -> Self {
            guard (100...599).contains(status) else { return .init(cause: .other) }
            if status == 503, let body, body.utf8.prefix(129).count <= 128,
               body.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "loading model" {
                return .init(cause: .modelLoading, httpStatus: status)
            }
            return .init(cause: .httpError, httpStatus: status)
        }

        package static var emptyResponse: Self { .init(cause: .emptyResponse) }
        package static var decodeFailed: Self { .init(cause: .decodeFailed) }
        package static var cancelled: Self { .init(cause: .cancelled) }
        package static var other: Self { .init(cause: .other) }
    }

    /// Known provider/model metadata and local planning assumptions must be
    /// distinguishable; an advertised maximum is not a measured capacity.
    package enum LimitSource: String, Sendable, Equatable {
        case providerAdvertised = "provider_advertised"
        case userOverride = "user_override"
        case catalogEstimate = "catalog_estimate"
        case fallbackEstimate = "fallback_estimate"
    }

    package struct Limit: Sendable, Equatable {
        package let tokens: Int
        package let source: LimitSource

        package init?(tokens: Int?, source: LimitSource) {
            guard let tokens, OrdinaryAttemptDiagnostics.positive(tokens) != nil else { return nil }
            self.tokens = tokens
            self.source = source
        }
    }

    /// One received provider report only, never aggregated across attempts
    /// or filled from UsageCapture's missing-number-to-zero conversion.
    package struct Usage: Sendable, Equatable {
        package let promptTokens: Int?
        package let completionTokens: Int?

        package init(promptTokens: Int?, completionTokens: Int?) {
            self.promptTokens = OrdinaryAttemptDiagnostics.nonnegative(promptTokens)
            self.completionTokens = OrdinaryAttemptDiagnostics.nonnegative(completionTokens)
        }
    }

    package struct Snapshot: Sendable {
        package let terminal: Terminal
        package let providerFinish: StreamFinishDiagnostic?
        package let doneMarkerObserved: Bool
        package let failure: Failure?
        /// The actual serialized max_tokens parameter, not the configured estimate.
        package let sentMaxOutputTokens: Int?
        package let contextLimit: Limit?
        package let outputLimit: Limit?
        package let usage: Usage
        /// Local measured byte counts, never provider input-token usage.
        package let wireBodyBytes: Int?
        package let systemInstructionBytes: Int?

        package init(terminal: Terminal, providerFinishValue: String?, doneMarkerObserved: Bool,
                     failure: Failure? = nil, sentMaxOutputTokens: Int? = nil,
                     contextLimit: Limit? = nil, outputLimit: Limit? = nil,
                     usage: Usage = .init(promptTokens: nil, completionTokens: nil),
                     wireBodyBytes: Int? = nil, systemInstructionBytes: Int? = nil) {
            self.terminal = terminal
            providerFinish = StreamFinishDiagnostic(providerValue: providerFinishValue)
            self.doneMarkerObserved = doneMarkerObserved
            self.failure = failure
            self.sentMaxOutputTokens = OrdinaryAttemptDiagnostics.positive(sentMaxOutputTokens)
            self.contextLimit = contextLimit
            self.outputLimit = outputLimit
            self.usage = usage
            self.wireBodyBytes = OrdinaryAttemptDiagnostics.nonnegative(wireBodyBytes)
            self.systemInstructionBytes = OrdinaryAttemptDiagnostics.nonnegative(systemInstructionBytes)
        }

        /// The provider explicitly reported a length/output-limit finish on a
        /// successfully received response. This is not context overflow,
        /// equality with max_tokens, or proof of the model's actual capacity.
        package var outputLimitReported: Bool {
            guard terminal == .response, failure == nil else { return false }
            switch providerFinish {
            case .length?, .maxTokens?, .maxOutputTokens?: return true
            default: return false
            }
        }

        /// Stable content-free diagnostic fields. UI localization belongs to a
        /// separate presentation layer; no provider strings or model text.
        package var metadataLine: String {
            [
                "terminal=" + terminal.rawValue,
                "finish_reason=" + (providerFinish?.rawValue ?? "not_reported"),
                "done_marker=" + (doneMarkerObserved ? "observed" : "not_observed"),
                "output_limit_reported=" + (outputLimitReported ? "yes" : "no"),
                "retry_reason=" + (failure?.cause.rawValue ?? "not_reported"),
                "http_status=" + OrdinaryAttemptDiagnostics.number(failure?.httpStatus),
                "sent_max_output_tokens=" + OrdinaryAttemptDiagnostics.number(sentMaxOutputTokens),
                "context_limit=" + OrdinaryAttemptDiagnostics.limit(contextLimit),
                "output_limit=" + OrdinaryAttemptDiagnostics.limit(outputLimit),
                "provider_prompt_tokens=" + OrdinaryAttemptDiagnostics.number(usage.promptTokens),
                "provider_completion_tokens=" + OrdinaryAttemptDiagnostics.number(usage.completionTokens),
                "wire_body_bytes=" + OrdinaryAttemptDiagnostics.number(wireBodyBytes),
                "system_instruction_bytes=" + OrdinaryAttemptDiagnostics.number(systemInstructionBytes)
            ].joined(separator: " · ")
        }
    }

    private static let maximumExactInteger = 9_007_199_254_740_991

    /// - Input: one optional count from an already typed source.
    /// - Output: exact valid number or nil.
    /// - What: preserves zero without inventing unavailable or negative numbers.
    /// - Dependencies: fixed safe JSON integer bound.
    private static func nonnegative(_ value: Int?) -> Int? {
        guard let value, (0...maximumExactInteger).contains(value) else { return nil }
        return value
    }

    /// - Input: optional limit.
    /// - Output: exact positive value or nil.
    /// - What: zero/missing does not describe a configured limit.
    /// - Dependencies: nonnegative.
    private static func positive(_ value: Int?) -> Int? {
        guard let value = nonnegative(value), value > 0 else { return nil }
        return value
    }

    /// - Input: numeric metadata.
    /// - Output: fixed decimal representation or not_reported.
    /// - What: never interpolates provider prose.
    /// - Dependencies: nonnegative.
    private static func number(_ value: Int?) -> String {
        nonnegative(value).map(String.init) ?? "not_reported"
    }

    /// - Input: one separately sourced limit observation.
    /// - Output: typed value and fixed provenance or not_reported.
    /// - What: never equates a fallback estimate with a provider limit.
    /// - Dependencies: Limit, number.
    private static func limit(_ value: Limit?) -> String {
        guard let value else { return "not_reported" }
        return number(value.tokens) + ":" + value.source.rawValue
    }
}
