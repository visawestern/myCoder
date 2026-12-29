import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary API attempt diagnostics — facts without raw data")
struct OrdinaryAttemptDiagnosticsTests {
    typealias D = OrdinaryAttemptDiagnostics

    @Test("Observed finish label and DONE are distinct from context or output estimates")
    func finishReasons() {
        for reason in ["length", "LENGTH", "max_tokens", "max_output_tokens"] {
            let sample = D.Snapshot(terminal: .response, providerFinishValue: reason, doneMarkerObserved: true)
            #expect(sample.outputLimitReported)
            #expect(sample.metadataLine.contains("output_limit_reported=yes"))
        }
        for reason in ["stop", "tool_calls", "content_filter", "context_length_exceeded", " LENGTH ", "unknown"] {
            let sample = D.Snapshot(terminal: .response, providerFinishValue: reason, doneMarkerObserved: true)
            #expect(!sample.outputLimitReported)
        }
        let missing = D.Snapshot(terminal: .response, providerFinishValue: nil, doneMarkerObserved: true,
                                 sentMaxOutputTokens: 100, usage: .init(promptTokens: 50, completionTokens: 100))
        #expect(!missing.outputLimitReported)
        #expect(missing.metadataLine.contains("finish_reason=not_reported"))
        #expect(missing.metadataLine.contains("done_marker=observed"))
        #expect(missing.metadataLine.contains("provider_completion_tokens=100"))
        let interrupted = D.Snapshot(terminal: .interrupted, providerFinishValue: "length", doneMarkerObserved: false)
        #expect(!interrupted.outputLimitReported)
        #expect(interrupted.metadataLine.contains("finish_reason=length"))
        let failed = D.Snapshot(terminal: .response, providerFinishValue: "length", doneMarkerObserved: true,
                                failure: .other)
        #expect(!failed.outputLimitReported)
    }

    @Test("Connection and loading evidence are separate, exact and never infer overflow")
    func retryCauses() {
        #expect(D.Failure.urlSession(code: URLError.Code.cannotConnectToHost.rawValue).cause == .connection)
        #expect(D.Failure.urlSession(code: URLError.Code.networkConnectionLost.rawValue).cause == .connection)
        #expect(D.Failure.urlSession(code: URLError.Code.timedOut.rawValue).cause == .timeout)
        #expect(D.Failure.urlSession(code: URLError.Code.cancelled.rawValue).cause == .cancelled)
        #expect(D.Failure.urlSession(code: nil).cause == .transportOther)
        let loading = D.Failure.http(status: 503, body: "Loading model")
        #expect(loading.cause == .modelLoading && loading.httpStatus == 503)
        #expect(D.Failure.http(status: 503, body: " \nLoading model\t").cause == .modelLoading)
        #expect(D.Failure.http(status: 500, body: "Loading model").cause == .httpError)
        #expect(D.Failure.http(status: 503, body: "model says Loading model, context exceeded").cause == .httpError)
        #expect(D.Failure.http(status: 503, body: String(repeating: "x", count: 129) + "Loading model").cause == .httpError)
        #expect(D.Failure.http(status: 0, body: "Loading model").httpStatus == nil)
        let sample = D.Snapshot(terminal: .failed, providerFinishValue: nil, doneMarkerObserved: false, failure: loading)
        #expect(!sample.outputLimitReported)
        #expect(sample.metadataLine.contains("retry_reason=model_loading"))
        #expect(sample.metadataLine.contains("http_status=503"))
    }

    @Test("Actual sent limit, advertised limits, fallback budget and usage keep their source")
    func numbersAndProvenance() throws {
        let context = try #require(D.Limit(tokens: 200_000, source: .fallbackEstimate))
        let output = try #require(D.Limit(tokens: 32_000, source: .providerAdvertised))
        let sample = D.Snapshot(terminal: .response, providerFinishValue: "length", doneMarkerObserved: true,
            sentMaxOutputTokens: 64, contextLimit: context, outputLimit: output,
            usage: .init(promptTokens: 0, completionTokens: 30), wireBodyBytes: 100, systemInstructionBytes: 75)
        #expect(sample.metadataLine.contains("sent_max_output_tokens=64"))
        #expect(sample.metadataLine.contains("context_limit=200000:fallback_estimate"))
        #expect(sample.metadataLine.contains("output_limit=32000:provider_advertised"))
        #expect(sample.metadataLine.contains("provider_prompt_tokens=0"))
        #expect(sample.metadataLine.contains("provider_completion_tokens=30"))
        #expect(sample.metadataLine.contains("wire_body_bytes=100"))
        #expect(sample.metadataLine.contains("system_instruction_bytes=75"))
        #expect(D.Limit(tokens: 0, source: .userOverride) == nil)
        #expect(D.Limit(tokens: Int.max, source: .catalogEstimate) == nil)
        let unknown = D.Snapshot(terminal: .failed, providerFinishValue: nil, doneMarkerObserved: false,
                                 sentMaxOutputTokens: 0, usage: .init(promptTokens: -1, completionTokens: Int.max),
                                 wireBodyBytes: -10, systemInstructionBytes: nil)
        #expect(unknown.metadataLine.contains("sent_max_output_tokens=not_reported"))
        #expect(unknown.metadataLine.contains("provider_prompt_tokens=not_reported"))
        #expect(unknown.metadataLine.contains("provider_completion_tokens=not_reported"))
        #expect(unknown.metadataLine.contains("wire_body_bytes=not_reported"))
    }

    @Test("Arbitrary raw provider strings never appear in metadata")
    func redaction() {
        let secret = "SYNTHETIC_SECRET /fake/private/project request-prompt"
        let sample = D.Snapshot(terminal: .failed, providerFinishValue: secret, doneMarkerObserved: false,
                                failure: .http(status: 503, body: secret + " Loading model"))
        #expect(sample.metadataLine.contains("finish_reason=other"))
        #expect(sample.metadataLine.contains("retry_reason=http_error"))
        for piece in ["SYNTHETIC_SECRET", "/fake/private/project", "request-prompt", "Loading model"] {
            #expect(!sample.metadataLine.contains(piece))
        }
    }
}
