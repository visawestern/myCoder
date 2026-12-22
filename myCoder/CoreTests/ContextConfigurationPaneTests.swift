import Testing
@testable import MyCoderCore

@Suite("Context settings presentation")
struct ContextConfigurationPaneTests {
    @Test("Only Agent has context rows; Indexing and unrelated tabs do not inherit them")
    func paneRouting() {
        guard case .agent(let rows)? = ContextConfigurationPane.forTab(.agent) else {
            Issue.record("Agent must route to the context chooser")
            return
        }
        #expect(rows.map(\.mode) == [.normal, .pointContext, .orchestrator])
        #expect(ContextConfigurationPane.forTab(.indexing) == .indexing)
        for tab in SettingsTab.allCases where tab != .agent && tab != .indexing {
            #expect(ContextConfigurationPane.forTab(tab) == nil, "\(tab) is not a context tab")
        }
    }

    @Test("Each row keeps its own mode and exact title and description localization keys")
    func modeRowsCarryLocalizedCopy() {
        guard case .agent(let rows)? = ContextConfigurationPane.forTab(.agent) else {
            Issue.record("No context options on the Agent tab")
            return
        }
        #expect(rows.map(\.titleKey) == [.locContextModeNormal, .locPointContext, .locContextModeOrchestrator])
        #expect(rows.map(\.descriptionKey) == [
            .locContextModeNormalDescription, .locPointContextDescription, .locContextModeOrchestratorDescription
        ])
        for language in [AppLanguage.english, .russian] {
            let titles = rows.map { AppLocalization.string($0.titleKey, language: language) }
            let descriptions = rows.map { AppLocalization.string($0.descriptionKey, language: language) }
            #expect(titles.allSatisfy { !$0.isEmpty })
            #expect(descriptions.allSatisfy { !$0.isEmpty })
            #expect(Set(titles).count == 3)
            #expect(Set(descriptions).count == 3)
        }
    }
}
