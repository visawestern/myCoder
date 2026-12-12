import Foundation
import Testing
@testable import myCoder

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
}
