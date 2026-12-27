import Foundation
import Testing
@testable import MyCoderCore

@Suite("Provider cache evidence is scoped to a single recorded wire event")
struct ProviderCacheUsageEvidenceTests {
    @Test("Chat Completions captures actual input, cache-read tokens and a reported USD charge")
    func documentedChatCompletionFields() throws {
        let body = #"{"id":"chatcmpl-42","object":"chat.completion","choices":[],"usage":{"prompt_tokens":2048,"prompt_tokens_details":{"cached_tokens":1536},"cost_usd":0.003}}"#
        let chunk = try ChatCompletionChunk.decode(Data(body.utf8))
        let evidence = try #require(chunk.usage?.recordedCacheUsage)
        #expect(evidence.promptTokens == 2048)
        #expect(evidence.cacheReadTokens == 1536)
        #expect(evidence.costUSD == 0.003)
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [body]).first)
        #expect(report.responseID == "chatcmpl-42")
        #expect(report.eventNumber == 1)
        #expect(report.usage == evidence)
    }

    @Test("DeepSeek alias agrees with canonical form and explicit zero is not unknown")
    func deepSeekAndZero() throws {
        let payload = #"data: {"id":"50230680-94ad-4227-a3d1-fcfc12f11fea","usage":{"prompt_tokens":"24","prompt_tokens_details":{"cached_tokens":0},"prompt_cache_hit_tokens":"0","prompt_cache_miss_tokens":24,"cost_usd":0}}"#
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [payload]).first)
        #expect(report.responseID == "50230680-94ad-4227-a3d1-fcfc12f11fea")
        #expect(report.usage.cacheReadTokens == 0)
        #expect(report.usage.promptTokens == 24)
        #expect(report.usage.costUSD == 0)

        let aliasOnly = #"{"usage":{"prompt_tokens":128,"prompt_cache_hit_tokens":96}}"#
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [aliasOnly]).first?.usage.cacheReadTokens == 96)
    }

    @Test("Missing cache count is unknown even with real prompt tokens, an uncached count or a generic cost")
    func missingAndUnscopedValues() throws {
        let body = #"{"choices":[],"usage":{"prompt_tokens":128,"prompt_cache_miss_tokens":32,"cache_read_input_tokens":29,"cost":0.14}}"#
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [body]).first)
        #expect(report.usage.promptTokens == 128)
        #expect(report.usage.cacheReadTokens == nil)
        #expect(report.usage.costUSD == nil)
        #expect(report.responseID == nil)
    }

    @Test("Malformed, negative, contradictory or out-of-range fields never become a cache hit",
          arguments: [
            #""prompt_tokens_details":{"cached_tokens":-1}"#,
            #""prompt_tokens_details":{"cached_tokens":5.25}"#,
            #""prompt_tokens_details":{"cached_tokens":"5.25"}"#,
            #""prompt_tokens_details":{"cached_tokens":true}"#,
            #""prompt_tokens_details":{"cached_tokens":"NaN"}"#,
            #""prompt_tokens_details":{"cached_tokens":null}"#,
            #""prompt_tokens_details":{"cached_tokens":9007199254740993}"#,
            #""prompt_tokens_details":{"cached_tokens":33}"#,
            #""prompt_tokens_details":{"cached_tokens":8},"prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":{"cached_tokens":null},"prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":false,"prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":true,"prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":"invalid","prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":5,"prompt_cache_hit_tokens":7"#,
            #""prompt_tokens_details":[7],"prompt_cache_hit_tokens":7"#,
          ])
    func rejectsMalformedReport(_ fields: String) throws {
        let body = """
        {"usage":{"prompt_tokens":32,\(fields),"cost_usd":-0.1}}
        """
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [body]).first)
        #expect(report.usage.promptTokens == 32)
        #expect(report.usage.cacheReadTokens == nil)
        #expect(report.usage.costUSD == nil)
    }

    @Test("Null canonical breakdown is absent, never zero; an explicit valid alias is independent")
    func nullDetailsAreNotAZeroCount() throws {
        let nullOnly = #"{"usage":{"prompt_tokens":32,"prompt_tokens_details":null}}"#
        let alias = #"{"usage":{"prompt_tokens":32,"prompt_tokens_details":null,"prompt_cache_hit_tokens":7}}"#
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [nullOnly]).first)
        #expect(report.usage.cacheReadTokens == nil)
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [alias]).first?.usage.cacheReadTokens == 7)
    }

    @Test("No input total is different from malformed or smaller-than-cache input total")
    func cacheEvidenceDoesNotInferInputTotal() throws {
        let onlyCache = #"{"usage":{"prompt_tokens_details":{"cached_tokens":16}}}"#
        let known = try #require(CapturedProviderCacheUsageReader.recentReports(events: [onlyCache]).first)
        #expect(known.usage.cacheReadTokens == 16)
        #expect(known.usage.promptTokens == nil)

        let inconsistent = #"{"usage":{"prompt_tokens":-1,"prompt_tokens_details":{"cached_tokens":16}}}"#
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [inconsistent]).isEmpty)
    }

    @Test("Retaining SSE totals does not synthesize cache evidence for the next event")
    func retainedTotalsDoNotBecomeDiagnosticFacts() throws {
        let first = try #require(ChatCompletionChunk.decode(Data(
            #"{"usage":{"prompt_tokens":32,"prompt_tokens_details":{"cached_tokens":16},"cost_usd":0.25}}"#.utf8
        )).usage)
        let last = try #require(ChatCompletionChunk.decode(Data(
            #"{"usage":{"completion_tokens":2}}"#.utf8
        )).usage)
        let cumulative = last.retainingOmitted(from: first)
        #expect(cumulative.promptTokens == 32)
        #expect(cumulative.completionTokens == 2)
        #expect(cumulative.costUSD == 0.25)
        #expect(!cumulative.recordedCacheUsage.hasReportedValue)
    }

    @Test("Response attribution is exact per event, including retries, duplicates and missing IDs")
    func capturedEventsDoNotInheritOrAggregate() {
        let first = #"{"id":"chatcmpl-first","usage":{"prompt_tokens":256,"prompt_tokens_details":{"cached_tokens":64}}}"#
        let second = #"{"id":"chatcmpl-second","usage":{"prompt_tokens":128}}"#
        let missingID = #"{"usage":{"prompt_tokens":16,"prompt_tokens_details":{"cached_tokens":0}}}"#
        let invalidID = #"{"id":"other response\n","usage":{"prompt_tokens":32}}"#
        let reports = CapturedProviderCacheUsageReader.recentReports(
            events: [first, "[DONE]", second, missingID, first, invalidID]
        )
        #expect(reports.map(\.eventNumber) == [1, 3, 4, 5, 6])
        #expect(reports.map(\.responseID) == ["chatcmpl-first", "chatcmpl-second", nil, "chatcmpl-first", nil])
        #expect(reports.map { $0.usage.cacheReadTokens } == [64, nil, 0, 64, nil])
    }

    @Test("Even unparseable non-null error fields disqualify otherwise valid usage",
          arguments: ["true", "false", "0", "7", "[]", "{}", "\"\"",
                      #"{"message":"failed"}"#, #""failed""#])
    func nonnullErrorEnvelopeIsUnknown(_ errorValue: String) {
        let body = """
        {"error":\(errorValue),"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7,"cost_usd":0}}
        """
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [body]).isEmpty)
    }

    @Test("An explicitly null error field does not disqualify the provider report")
    func nullErrorAllowsRecordedUsage() throws {
        let body = #"{"error":null,"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7,"cost_usd":0}}"#
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [body]).first)
        #expect(report.usage.cacheReadTokens == 7)
        #expect(report.usage.costUSD == 0)
    }

    @Test("Raw fallback, nested model prose and provider error envelopes are never read as usage")
    func rejectsForeignOrErrorPayloads() {
        let nested = #"{"choices":[{"message":{"content":"{\"usage\":{\"prompt_tokens_details\":{\"cached_tokens\":7}}}"}}]}"#
        let error = #"{"error":{"message":"network"},"usage":{"prompt_tokens":5,"prompt_cache_hit_tokens":1}}"#
        let events = [nested, error, "[DONE]", "plain fallback", "{", #"{"usage":null}"#]
        #expect(CapturedProviderCacheUsageReader.recentReports(events: nil).isEmpty)
        #expect(CapturedProviderCacheUsageReader.recentReports(events: events).isEmpty)
    }

    @Test("Ambiguous duplicate members cannot supply recorded cache evidence",
          arguments: [
            #"{"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7,"prompt_cache_hit_tokens":16}}"#,
            #"{"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7,"prompt_cache_hit_tokens":7}}"#,
            #"{"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7,"prompt_cache_hit_t\u006fkens":16}}"#,
            #"{"usage":{"prompt_tokens":32,"prompt_tokens_details":{"cached_tokens":7,"cached_tokens":16}}}"#,
            #"{"usage":{"prompt_tokens_details":{"cached_tokens":7},"prompt_tokens_details":{"cached_tokens":16}}}"#,
            #"{"usage":{"prompt_tokens":32,"prompt_cache_hit_tokens":7},"usage":{"prompt_cache_hit_tokens":16}}"#,
            #"{"error":true,"error":null,"usage":{"prompt_cache_hit_tokens":7}}"#,
            #"{"id":"first","id":"second","usage":{"prompt_cache_hit_tokens":7}}"#,
            #"{"choices":[{"delta":{"content":"first","content":"second"}}],"usage":{"prompt_cache_hit_tokens":7}}"#
          ])
    func ambiguousMemberReportsAreUnknown(_ event: String) {
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [event]).isEmpty)
        #expect(CapturedProviderCacheUsageReader.recentReports(events: ["data: \(event)"]).isEmpty)
    }

    @Test("Recorded envelopes with trailing object or array commas are not evidence",
          arguments: [
            #"{"usage":{"prompt_cache_hit_tokens":7},}"#,
            #"{"usage":{"prompt_cache_hit_tokens":7,}}"#,
            #"{"choices":[{},],"usage":{"prompt_cache_hit_tokens":7}}"#,
            "{\"choices\":[{}, \r\n ],\"usage\":{\"prompt_cache_hit_tokens\":7}}"
          ])
    func malformedTrailingCommasAreUnknown(_ event: String) {
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [event]).isEmpty)
    }

    @Test("Repeated names in separate objects and quoted structural bytes are unambiguous")
    func unambiguousMembersArePreserved() throws {
        let body = #"{"id":"response-1","choices":[{"delta":{"content":"a: { \",}"}},{"delta":{"content":"b \\:,]"}}],"usage":{"prompt_tokens":32,"prompt_tokens_details":{"cached_t\u006fkens":7},"cost_usd":0}}"#
        let report = try #require(CapturedProviderCacheUsageReader.recentReports(events: [body]).first)
        #expect(report.responseID == "response-1")
        #expect(report.usage.promptTokens == 32)
        #expect(report.usage.cacheReadTokens == 7)
        #expect(report.usage.costUSD == 0)
    }

    @Test("Reporting work is bounded to the recent captured suffix, without shifting provenance")
    func eventWindowAndPayloadBounds() {
        let usage = #"{"usage":{"prompt_tokens":3,"prompt_tokens_details":{"cached_tokens":1}}}"#
        let tooBig = usage + String(repeating: " ", count: 64 * 1024)
        let events = [usage] + Array(repeating: "[DONE]", count: 129)
            + Array(repeating: usage, count: 9) + [tooBig]
        let reports = CapturedProviderCacheUsageReader.recentReports(events: events)
        #expect(reports.map(\.eventNumber) == Array(132...139))
        #expect(reports.allSatisfy { $0.usage.cacheReadTokens == 1 })
        #expect(CapturedProviderCacheUsageReader.recentReports(events: [usage, tooBig]).map(\.eventNumber) == [1])
        #expect(CapturedProviderCacheUsageReader.recentReports(
            events: [usage] + Array(repeating: "[DONE]", count: 128)
        ).isEmpty)
    }
}
