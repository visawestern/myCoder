import Testing
import Foundation
@testable import myCoder

/// Иерархия меню «Добавить внутреннюю модель»: провайдер → категория →
/// семейство → модель. Все уровни закрыты по умолчанию (owner directive
/// 2026-12-03): провайдер раскрывается только кликом, и его категории не
/// рисуются, пока он свёрнут.
@Suite("Меню внутренних моделей — уровни свёрнуты по умолчанию")
struct InternalModelsSectionTests {

    private func items() -> [ModelDropdownItem] {
        // Категория провайдера с двумя семействами, как их строит общий
        // `ModelDropdownItemsLogic` для одной категории.
        [
            .groupHeader(key: "openrouter::aion-labs", prefix: "aion-labs", count: 6),
            .familyHeader(key: "openrouter::aion-labs::family", family: "aion-labs", count: 6),
            .model("aion-labs/llama-3-8b"),
            .model("aion-labs/llama-3-70b")
        ]
    }

    @Test("Свёрнутый провайдер не показывает свои категории")
    func collapsedProviderRendersNoRows() {
        let rows = InternalModelsSection.providerRows(
            providerID: "openrouter",
            items: items(),
            expandedGroups: []
        )
        #expect(rows.isEmpty, "провайдер свёрнут — категории под ним не рисуются")
    }

    @Test("Раскрытый провайдер показывает свои категории")
    func expandedProviderRendersRows() {
        let rows = InternalModelsSection.providerRows(
            providerID: "openrouter",
            items: items(),
            expandedGroups: [InternalModelsSection.providerKey("openrouter")]
        )
        #expect(rows == items(), "провайдер раскрыт — категории на месте")
    }

    @Test("Ключ провайдера не путается с ключом категории")
    func providerKeyIsDistinctFromCategoryKey() {
        let providerKey = InternalModelsSection.providerKey("openrouter")
        let categoryKey = ModelGroupingLogic.groupKey(prefix: "aion-labs", providerID: "openrouter")
        #expect(providerKey != categoryKey)
        #expect(providerKey == "provider::openrouter")
        // Раскрытая категория не должна заодно раскрывать провайдера.
        #expect(InternalModelsSection.providerRows(
            providerID: "openrouter",
            items: items(),
            expandedGroups: [categoryKey]
        ).isEmpty)
    }
}