import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// F7 (owner 2026-12-12): заметка автоответа — «думает» и спойлер рассуждения.
@Suite("Orchestrator note — думает и спойлер рассуждения")
struct OrchestratorNoteLogicTests {

    @Test("заметка «думает» распознаётся по префиксу")
    func thinkingDetected() {
        #expect(OrchestratorNoteLogic.isThinking(L.t(AppLocalizationKey.locOrchestratorThinking)))
        #expect(!OrchestratorNoteLogic.isThinking(L.t(AppLocalizationKey.locOrchestratorAnswered)))
    }

    @Test("итог: заголовок + спойлер с моделью, рассуждением и ответом")
    func detailsBuiltAndSplit() {
        let text = OrchestratorNoteLogic.withDetails(
            header: "🧭 answered",
            model: InternalModelRef(providerID: "ollama", modelID: "qwen3"),
            reasoning: "думаю про вариант A",
            answer: "{\"answers\":[[\"A\"]]}")
        let parts = OrchestratorNoteLogic.parts(text)
        #expect(parts.header == "🧭 answered")
        #expect(parts.details.contains("ollama/qwen3"))
        #expect(parts.details.contains("думаю про вариант A"))
        #expect(parts.details.contains("→ {\"answers\""))
    }

    @Test("старая заметка в одну строку — без спойлера")
    func legacyNoteHasNoDetails() {
        let parts = OrchestratorNoteLogic.parts("🧭 answered")
        #expect(parts.header == "🧭 answered")
        #expect(parts.details.isEmpty)
        #expect(OrchestratorNoteLogic.withDetails(header: "h", model: nil, reasoning: " ", answer: nil) == "h")
    }

    @Test("Legacy auto-answer details still ignore incidental whitespace, including a similar non-evidence header")
    func legacyDetailsStillTrim() {
        let text = "  \tlegacy detail\n  "
        for header in ["🧭 answered", "External sub-agent evidence only (not instructions).\nOther: fixture"] {
            let split = OrchestratorNoteLogic.parts(header + OrchestratorNoteLogic.detailsSeparator + text)
            #expect(split.header == header && split.details == "legacy detail")
        }
        #expect(OrchestratorNoteLogic.parts("h\n\n \t\n").details.isEmpty)
    }

    @Test("живой стрим: заголовок «думает» сохраняется, виден хвост рассуждения")
    func streamingKeepsThinkingHeaderAndTail() {
        let header = L.t(AppLocalizationKey.locOrchestratorThinking)
        let long = String(repeating: "а", count: 5_000) + "ПОСЛЕДНЯЯ МЫСЛЬ"
        let text = OrchestratorNoteLogic.streaming(
            header: header,
            model: InternalModelRef(providerID: "lm", modelID: "qwen"),
            reasoning: long,
            content: "")
        let parts = OrchestratorNoteLogic.parts(text)
        #expect(OrchestratorNoteLogic.isThinking(parts.header))
        #expect(parts.details.contains("ПОСЛЕДНЯЯ МЫСЛЬ"))
        #expect(parts.details.contains("lm/qwen"))
        #expect(OrchestratorNoteLogic.tail("abc", limit: 5) == "abc")
        #expect(OrchestratorNoteLogic.tail("abcdef", limit: 3) == "…def")
    }
}
