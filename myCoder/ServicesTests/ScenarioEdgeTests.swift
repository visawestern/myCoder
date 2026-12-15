import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Phase 3 (нестандартные сценарии): пустой/пробельный ответ провайдера,
/// гигантское рассуждение, дубликаты вызовов одного ответа.
/// Чистая логика конвейера — без сети и UI.
@Suite("Phase 3 edge scenarios — пустой ввод, дубли, объёмы")
struct ScenarioEdgeTests {

    @Test("пустой ответ: нет вызовов, нет malformed-feedback, финальный текст пуст")
    func emptyResponsePipeline() {
        #expect(WebToolProtocolEmulator.parseToolCalls(from: "").isEmpty)
        #expect(WebToolProtocolEmulator.malformedToolBlockFeedback(from: "") == nil)
        // Пустой ответ — "финальный" для цикла: ход завершается пустым текстом, без зависания.
        #expect(WebToolProtocolEmulator.isFinalResponse(""))
        #expect(ToolProtocolStripping.visibleText(from: "").isEmpty)
    }

    @Test("пробельный ответ не рождает вызовов и не падает")
    func whitespaceResponsePipeline() {
        let text = "   \n\n  \t "
        #expect(WebToolProtocolEmulator.parseToolCalls(from: text).isEmpty)
        #expect(ToolProtocolStripping.visibleText(from: text).isEmpty)
    }

    @Test("гигантское рассуждение обрезается в evidence ревьюера")
    func hugeReasoningBoundedInEvidence() {
        let huge = String(repeating: "мысли ", count: 200_000)
        let parts: [MessagePartContent] = [
            .reasoning(huge),
            .toolCall(name: "read_file", args: "path=a.md", result: "ok", callID: "1"),
        ]
        let text = TurnToolEvidence.evidenceText(parts: parts, fallbackContent: "fb")
        #expect(text.count <= TurnToolEvidence.maxEvidenceCharacters + 2000)
        #expect(!text.contains("мысли мысли"))
    }

    @Test("один вызов в двух диалектах одного ответа исполняется один раз")
    func duplicateCallAcrossDialectsRunsOnce() {
        let text = """
        ```tool
        {"name": "read_file", "args": {"path": "a.md"}}
        ```
        <tool_call>{"name": "read_file", "arguments": {"path": "a.md"}}</tool_call>
        """
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        let reads = calls.filter { WebToolProtocolEmulator.canonicalized($0).name == "read_file" }
        #expect(reads.count == 1)
    }

    @Test("повторный идентичный вызов в одном ходе обслуживается кэшем без перезапуска")
    func repeatCacheRoundtrip() {
        var cache = ToolCallRepeatCache()
        let call = WebToolCall(name: "grep", arguments: ["pattern": "needle", "path": "."])
        #expect(cache.cachedResult(for: call) == nil)
        cache.record(call: call, result: "src/A.swift:1: needle")
        #expect(cache.cachedResult(for: call) == "src/A.swift:1: needle")
    }
}
