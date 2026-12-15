import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Edge-ветви ProviderAutoDetector (чистые парсеры + mock probe) и
/// WebSessionSummarizer (чистые eval/bound).
@Suite("Provider detection / summarizer — edge-ветви")
struct ProviderDetectionEdgeTests {

    @Test("isLikelyLocal: localhost/private/hostname")
    func likelyLocal() {
        #expect(ProviderAutoDetector.isLikelyLocal("127.0.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("localhost"))
        #expect(ProviderAutoDetector.isLikelyLocal("::1"))
        #expect(!ProviderAutoDetector.isLikelyLocal("api.openai.com"))
    }

    @Test("parseOllamaTags/parseOpenAIModels/parseOpenCodeProviders")
    func parsers() {
        let ollama = Data(#"{"models":[{"name":"llama3:latest"},{"name":"mistral"}]}"#.utf8)
        #expect(ProviderAutoDetector.parseOllamaTags(ollama)?.count == 2)
        #expect(ProviderAutoDetector.parseOllamaTags(Data("bad".utf8)) == nil)

        let openai = Data(#"{"data":[{"id":"gpt-4"},{"id":"gpt-3"}]}"#.utf8)
        #expect(ProviderAutoDetector.parseOpenAIModels(openai)?.count == 2)
        #expect(ProviderAutoDetector.parseOpenAIModels(Data("bad".utf8)) == nil)

        let opencode = Data(#"{"providers":[{"id":"opencode","models":{"m1":{},"m2":{}}}]}"#.utf8)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(opencode)?.count == 2)
        #expect(ProviderAutoDetector.parseOpenCodeProviders(Data("bad".utf8)) == nil)
    }

    @Test("WebSessionSummarizer: estimateTokens/maxTokens/boundTranscript")
    func summarizerPure() {
        #expect(WebSessionSummarizer.estimateTokens(in: "") == 1)
        #expect(WebSessionSummarizer.estimateTokens(in: "hello world") > 0)
        #expect(WebSessionSummarizer.maxTokensBeforeSummary(restartCount: 0) > 0)
        #expect(WebSessionSummarizer.maxTokensBeforeSummary(restartCount: 5) > WebSessionSummarizer.maxTokensBeforeSummary(restartCount: 0))
        #expect(WebSessionSummarizer.boundTranscript(String(repeating: "x", count: 100000)).count < 100000)
    }
}
