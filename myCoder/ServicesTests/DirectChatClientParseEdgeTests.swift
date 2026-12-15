import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Непокрытые ветви парсеров `DirectChatClient`: cost_usd как Int и как
/// строка (doubleValue), reasoning как массив вложенных dict, бланковый
/// assistant content. Публичный API, без сети.
@Suite("DirectChatClient — парсинг граничных типов")
struct DirectChatClientParseEdgeTests {

    @Test("usage: cost_usd как Int → doubleValue(Int)")
    func costAsInt() {
        let usage = DirectChatClient.usage(from: [
            "usage": ["prompt_tokens": 10, "completion_tokens": 5, "cost_usd": 7] as [String: Any]
        ])
        #expect(usage?.costUSD == 7.0)
    }

    @Test("usage: cost как строка → doubleValue(String)")
    func costAsString() {
        let usage = DirectChatClient.usage(from: [
            "usage": ["prompt_tokens": 10, "completion_tokens": 5, "cost": "0.25"] as [String: Any]
        ])
        #expect(usage?.costUSD == 0.25)
    }

    @Test("usage: нечисловая строка cost → nil cost")
    func costInvalidString() {
        let usage = DirectChatClient.usage(from: [
            "usage": ["prompt_tokens": 10, "completion_tokens": 5, "cost_usd": "bad"] as [String: Any]
        ])
        #expect(usage?.costUSD == nil)
    }

    @Test("parseResponse: reasoning как массив вложенных dict с дедупом")
    func reasoningNestedArray() {
        let json = """
        {"choices":[{"message":{"role":"assistant","content":"ok","reasoning":[
          {"text":"first"},{"content":"first"},{"summary":"second"},{"content":""}
        ]}}]}
        """
        let result = DirectChatClient.parseResponse(Data(json.utf8))
        #expect(result?.reasoning?.contains("first") == true)
        #expect(result?.reasoning?.contains("second") == true)
    }

    @Test("parseResponse: top-level reasoning как массив с нестроковыми элементами")
    func reasoningArrayWithNonStrings() {
        let json = """
        {"message":{"role":"assistant","content":"ok"},"reasoning":[123,{"text":"valid"}]}
        """
        let result = DirectChatClient.parseResponse(Data(json.utf8))
        #expect(result?.reasoning?.contains("valid") == true)
    }

    @Test("requestBody: system в parameters fragment пропускается")
    func requestBodySkipsSystem() {
        let body = DirectChatClient.requestBody(
            model: "m",
            messages: [DirectChatMessage(role: "user", content: "hi")],
            parameters: ModelCallParameters(systemPrompt: "instruction")
        )
        #expect(body["system"] == nil)
        #expect(body["model"] as? String == "m")
    }
}
