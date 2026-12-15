import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `OpenCodeToolStatusLogic`: все форматы `extractOutput`
/// (result/output, metadata, content/message/data/text/response, вложенный
/// result и function) и статусы isPending. Чистая логика.
@Suite("OpenCode tool status — все форматы вывода")
struct OpenCodeToolStatusEdgeTests {

    @Test("isPending: все статусы и OUTPUT-override")
    func isPendingAllStatuses() {
        for s in ["running", "pending", "in_progress", "started", "RUNNING "] {
            #expect(OpenCodeToolStatusLogic.isPending(status: s, output: nil))
        }
        for s in ["completed", "complete", "done", "success", "finished",
                  "error", "failed", "cancelled", "canceled"] {
            #expect(!OpenCodeToolStatusLogic.isPending(status: s, output: nil))
        }
        // Явный "running" возвращает true сразу (ранний case) — output его не перебивает.
        #expect(OpenCodeToolStatusLogic.isPending(status: "running", output: "result"))
        // Неизвестный статус с непустым output считается завершённым.
        #expect(!OpenCodeToolStatusLogic.isPending(status: "unknown", output: "result"))
        #expect(!OpenCodeToolStatusLogic.isPending(status: "unknown", output: "   "))
        #expect(OpenCodeToolStatusLogic.isPending(status: nil, output: nil))
        #expect(OpenCodeToolStatusLogic.isPending(status: "", output: nil))
    }

    @Test("extractOutput: nil и стандартные строковые ключи")
    func extractStandardKeys() {
        #expect(OpenCodeToolStatusLogic.extractOutput(from: nil) == nil)
        #expect(OpenCodeToolStatusLogic.extractOutput(from: ["output": "o"]) == "o")
        #expect(OpenCodeToolStatusLogic.extractOutput(from: ["result": "r"]) == "r")
        #expect(OpenCodeToolStatusLogic.extractOutput(from: [:]) == nil)
    }

    @Test("extractOutput: структурированные output/result/metadata")
    func extractStructured() {
        let out = OpenCodeToolStatusLogic.extractOutput(
            from: ["output": ["line": "x"] as [String: Any]])
        #expect(out?.contains("line") == true)
        let res = OpenCodeToolStatusLogic.extractOutput(
            from: ["result": ["ok": true] as [String: Any]])
        #expect(res?.contains("ok") == true)
        let meta = OpenCodeToolStatusLogic.extractOutput(
            from: ["metadata": ["k": "v"] as [String: Any]])
        #expect(meta?.contains("k") == true)
    }

    @Test("extractOutput: agentRouter-ключи content/message/data/text/response")
    func extractRouterKeys() {
        for key in ["content", "message", "data", "text", "response"] {
            let out = OpenCodeToolStatusLogic.extractOutput(from: [key: "value-\(key)"])
            #expect(out == "value-\(key)", "ключ \(key)")
        }
    }

    @Test("extractOutput: вложенный result сериализуется в JSON")
    func extractNestedResult() {
        // Прод сначала проверяет `if let value = state["result"]` (любой тип) и
        // сериализует словарь в JSON; ветвь разбора nestedResult["content"] и т.д.
        // потому недостижима. Фиксируем ЧЕСТНОЕ поведение, а не воображаемое.
        for key in ["content", "message", "text", "output"] {
            let nested = [key: "nested-\(key)"] as [String: Any]
            let out = OpenCodeToolStatusLogic.extractOutput(from: ["result": nested])
            #expect(out?.contains("nested-\(key)") == true, "ключ \(key)")
        }
        let fallback = OpenCodeToolStatusLogic.extractOutput(
            from: ["result": ["other": 1] as [String: Any]])
        #expect(fallback?.contains("other") == true)
    }

    @Test("extractOutput: OpenAI function.output / function.arguments")
    func extractFunctionFields() {
        let out = OpenCodeToolStatusLogic.extractOutput(
            from: ["function": ["output": "fn-out"] as [String: Any]])
        #expect(out == "fn-out")
        let args = OpenCodeToolStatusLogic.extractOutput(
            from: ["function": ["arguments": "{\"a\":1}"] as [String: Any]])
        #expect(args == "{\"a\":1}")
    }
}
