import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Транспортные ветви `LiveSpecCompletionProvider` через DI-шов `transport`:
/// openAICompatible и openCodeServe. Без реальной сети.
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

    @Test("complete: openCodeServe — возвращает content ответа")
    func openCodeServe() async throws {
        // Serve-протокол: сначала POST /session → {"id"}, затем POST /message → parts.
        let transport = TwoStepServeTransport()
        let provider = LiveSpecCompletionProvider(transport: transport)
        let req = SpecCompletionRequest(
            route: .openCodeServe(baseURL: "http://127.0.0.1:4096",
                                  headers: ["Authorization": "Bearer k"],
                                  providerID: "p", model: "m"),
            messages: [DirectChatMessage(role: "user", content: "hi")]
        )
        let text = try await provider.complete(req)
        #expect(text == "serve spec")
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

/// Serve-транспорт: первый POST создаёт сессию, второй возвращает текст.
private struct TwoStepServeTransport: DirectChatTransport {
    func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? {
        if !url.contains("/message") {
            return (200, Data(#"{"id":"s1"}"#.utf8))
        }
        return (200, Data(#"{"parts":[{"type":"text","text":"serve spec"}]}"#.utf8))
    }
    func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
}
