import Testing
@testable import myCoder

/// Чистая сводка обновления моделей: количество выбираемых моделей и
/// честное упоминание gated-записей (audit 2026-09-06).
@Suite("WebModelRefreshLogic — summarizing message")
struct WebModelRefreshLogicMessageTests {

    @Test("single model without gated entries")
    func singleModel() {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 1, selectableCount: 1, gatedCount: 0)
        #expect(text.contains("Kimi"))
        #expect(!text.contains("require a higher plan"))
    }

    @Test("selectable count is reported, gated entries are named honestly")
    func gatedModels() {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 3, selectableCount: 2, gatedCount: 1)
        #expect(text.contains("Kimi"))
        #expect(text.contains("1 more require a higher plan"))
        #expect(text.contains("2"))
    }
}
