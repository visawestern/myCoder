import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Транспортные ветви `LiveSpecCompletionProvider` через DI-шов `transport`:
/// Direct OpenAI-compatible API. Без реальной сети.
@Suite("Spec planner — транспортные ветви")
struct SpecPlannerProviderTransportTests {

    private func responseJSON(_ content: String) -> Data {
        Data(#"{"choices":[{"message":{"role":"assistant","content":"\#(content)"}}]}"#.utf8)
    }

    @Test("complete: openAICompatible — возвращает content ответа")
    func openAICompatible() async throws {
        let transport = MockDirectChatTransport(
            response: (200, responseJSON("spec text")))
        let provider = LiveSpecCompletionProvider(transport: transport)
        let req = SpecCompletionRequest(
            route: .openAICompatible(baseURL: "https://api.test/v1", apiKey: "k", model: "m"),
            messages: [DirectChatMessage(role: "user", content: "hi")]
        )
        let text = try await provider.complete(req)
        #expect(text == "spec text")
    }

    @Test("complete: transport failure — ошибка пробрасывается")
    func transportFailure() async {
        let transport = MockDirectChatTransport(response: nil)
        let provider = LiveSpecCompletionProvider(transport: transport)
        let req = SpecCompletionRequest(
            route: .openAICompatible(baseURL: "https://api.test/v1", apiKey: nil, model: "m"),
            messages: [DirectChatMessage(role: "user", content: "hi")]
        )
        do {
            _ = try await provider.complete(req)
            Issue.record("expected transport error")
        } catch {
            // честно проброшенная ошибка транспорта
        }
    }
}
