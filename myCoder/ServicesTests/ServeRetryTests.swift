import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

extension ACPTransportTests {
    @Test("ACP: пустой HTTP 200 требует повтора и уведомления")
    func retryEmptyCompletion() async throws {
        var attempts = 0
        var notices: [Int] = []
        let response = try await ACPClient.retryingCompletion(
            sleep: { _ in }, jitter: { 0 }, onStatus: { notices.append($0.nextAttempt) }
        ) {
            attempts += 1
            guard attempts <= 2 else { throw CancellationError() }
            let text = attempts == 1 ? "   " : "OK"
            let json = """
            {"id":"c","object":"chat.completion","created":1,"model":"m",
             "choices":[{"index":0,"message":{"role":"assistant","content":"\(text)"}}]}
            """
            return try JSONDecoder().decode(ACPChatResponse.self, from: Data(json.utf8))
        }
        #expect(response.choices.first?.message.content == "OK")
        #expect(notices == [2])
    }
}
