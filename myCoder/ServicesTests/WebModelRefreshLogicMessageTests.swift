import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистая сводка обновления моделей: количество выбираемых моделей и
/// честное упоминание gated-записей (audit 2026-09-06).
@Suite("WebModelRefreshLogic — summarizing message")
struct WebModelRefreshLogicMessageTests {

    @Test("single model without gated entries")
    func singleModel() {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 1, selectableCount: 1, gatedCount: 0,
            language: .english)
        #expect(text == "Loaded 1 model from Kimi.")
        #expect(!text.contains("require a higher plan"))
    }

    @Test("selectable count is reported, gated entries are named honestly")
    func gatedModels() {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 3, selectableCount: 2, gatedCount: 1,
            language: .english)
        #expect(text.contains("Kimi"))
        #expect(text.contains("1 more require a higher plan"))
        #expect(text.contains("2"))
    }

    @Test("provider and count use the correct slots in every language", arguments: AppLanguage.allCases)
    func providerAndCountInEveryLanguage(language: AppLanguage) {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 3, selectableCount: 2, gatedCount: 0,
            language: language)

        #expect(text.contains("Kimi"), "provider missing for \(language.rawValue): \(text)")
        #expect(text.contains("2"), "count missing for \(language.rawValue): \(text)")
        #expect(!text.contains("%"), "unexpanded format placeholder for \(language.rawValue): \(text)")
    }

    @Test("English plural follows the displayed selectable count")
    func englishPluralFollowsSelectableCount() {
        let text = WebModelRefreshLogic.loadedModelsMessage(
            displayName: "Kimi", resolvedCount: 2, selectableCount: 1, gatedCount: 1,
            language: .english)

        #expect(text.hasPrefix("Loaded 1 model from Kimi."))
    }
}
