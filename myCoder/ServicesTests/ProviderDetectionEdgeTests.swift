import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Проверки ProviderAutoDetector: разбор адресов и тестовые ответы.
@Suite("Provider detection — edge-ветви")
struct ProviderDetectionEdgeTests {

    @Test("isLikelyLocal: localhost/private/hostname")
    func likelyLocal() {
        #expect(ProviderAutoDetector.isLikelyLocal("127.0.0.1"))
        #expect(ProviderAutoDetector.isLikelyLocal("localhost"))
        #expect(ProviderAutoDetector.isLikelyLocal("::1"))
        #expect(!ProviderAutoDetector.isLikelyLocal("api.openai.com"))
    }

    @Test("parseOpenAIModels")
    func parsers() {

        let openai = Data(#"{"data":[{"id":"gpt-4"},{"id":"gpt-3"}]}"#.utf8)
        #expect(ProviderAutoDetector.parseOpenAIModels(openai)?.count == 2)
        #expect(ProviderAutoDetector.parseOpenAIModels(Data("bad".utf8)) == nil)

    }

}
