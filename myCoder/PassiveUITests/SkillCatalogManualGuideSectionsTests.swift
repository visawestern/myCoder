import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderUI

@Suite("Manual skill guide limits, quality checks and scoped evidence")
struct SkillCatalogManualGuideSectionsTests {
    @Test("Shipped manual guides expose explicit guidance without changing the installable inventory")
    func bundledManualSections() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let operational = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == operational)
        #expect(operational.skills.count == 52 && operational.mcpServers.count == 26)
        let inventory = SkillCatalogManualInventory(
            skills: document.skills, referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        let manuals = page.cards.compactMap(\.manualReference)
        #expect(inventory.invalidCount == 0 && manuals.count == 9)
        let actual = manuals.compactMap { manual -> SkillCatalogManualGuideSectionsDeclaration.Record? in
            guard case .recorded(let details) = manual.guideSections else { return nil }
            return details
        }
        #expect(actual.count == 9)
        #expect(actual.allSatisfy { !$0.limitations.isEmpty && !$0.qualityChecks.isEmpty && !$0.example.isEmpty })
        let recordedIDs = manuals.compactMap { manual -> String? in
            guard case .recorded(let details) = manual.guideSections, details.fixtureObservation != nil else { return nil }
            return manual.guideID
        }
        #expect(recordedIDs == [
            "manual-pwa-render-planning", "manual-static-html-source-reading", "manual-swiftui-macos-line-wrapping"
        ])
    }

    @Test("Manual search can match a quality criterion with exact declared task, stack and edition")
    func findsDeclaredQualityCriterion() throws {
        let document = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        let inventory = SkillCatalogManualInventory(skills: document.skills, manualReferences: document.manualReferences)
        var selection = SkillCatalogManualBrowseSelection()
        selection.setQuery("граничные кадры перехода")
        selection.setVersionFilter(.declared("1.0"))
        let page = inventory.page(for: selection)
        let video = try #require(page.cards.first)
        let manual = try #require(video.manualReference)
        #expect(page.cards.map(\.id) == ["manual-reference:manual-3d-video-workflow@1.0"])
        let stack: String = try #require(manual.stackTags.first)
        let task: String = try #require(manual.taskTags.first)
        selection.setStack(stack)
        selection.setTask(task)
        #expect(inventory.page(for: selection).cards.map(\.id) == [video.id])
        selection.setTask("source-reading")
        #expect(inventory.page(for: selection).cards.isEmpty)
    }

    @Test("A recorded observation has its own date and source; another edition remains unverified")
    func displaysDistinctEvidence() throws {
        let date = "2024-02-29"
        let proof = ["recordedAt": date, "source": "Fixture revision abc123", "outcome": "One local row wrapped"]
        let catalog = try fixtureDocument([
            fixtureEdition("1.0", sections: sections(observation: proof)),
            fixtureEdition("1.1", sections: sections())
        ])
        let inventory = SkillCatalogManualInventory(skills: catalog.skills, manualReferences: catalog.manualReferences)
        let manual = inventory.page(for: SkillCatalogManualBrowseSelection()).cards.compactMap(\.manualReference)
        #expect(manual.count == 2)
        let first = try #require(manual.first)
        let second = try #require(manual.last)
        let observed = SkillCatalogManualGuideSectionsDisplay.lines(first.guideSections, language: .english)
        let unknown = SkillCatalogManualGuideSectionsDisplay.lines(second.guideSections, language: .english)
        #expect(observed == [
            "Declared limitations:\n• Local example only", "Declared quality checks:\n• Check the geometry",
            "Example: Measure a synthetic wrapping label",
            "Recorded fixture observation (not a compatibility claim): 2024-02-29\nFixture revision abc123\nOne local row wrapped"
        ])
        #expect(first.editedAt == "2024-01-02" && observed.allSatisfy { !$0.contains("2024-01-02") })
        #expect(unknown.last == "No fixture observation recorded")
        #expect(unknown.allSatisfy { !$0.contains("Fixture revision abc123") })
        let ru = SkillCatalogManualGuideSectionsDisplay.lines(first.guideSections, language: .russian)
        #expect(ru.last?.hasPrefix("Записанное наблюдение на фикстуре (не подтверждает совместимость): \(date)") == true)
    }

    @Test("Missing, malformed, oversized and impossible dated metadata do not erase unrelated cards")
    func quarantinesInvalidSections() throws {
        let malformed = ["recordedAt": "2023-02-29", "source": "local", "outcome": "Observed"]
        let valid = String(repeating: "я", count: 192)
        var exact = sections()
        exact["limitations"] = [valid]
        var over = exact
        over["limitations"] = [valid + "я"]
        let document = try fixtureDocument([
            fixtureEdition("1.0"), fixtureEdition("2.0", sections: "not an object"),
            fixtureEdition("3.0", sections: sections(observation: malformed)),
            fixtureEdition("4.0", sections: over), fixtureEdition("5.0", sections: exact)
        ])
        let inventory = SkillCatalogManualInventory(skills: document.skills, manualReferences: document.manualReferences)
        let cards = inventory.page(for: SkillCatalogManualBrowseSelection()).cards
        let details = cards.compactMap { $0.manualReference?.guideSections }
        #expect(!inventory.manualReferencesUnavailable && inventory.invalidCount == 0)
        #expect(inventory.catalogEntryCount == 1 && inventory.manualReferenceCount == 5)
        #expect(Array(details.prefix(4)) == [.unrecorded, .unavailable, .unavailable, .unavailable])
        guard case .recorded(let accepted)? = details.last else {
            Issue.record("384 UTF-8 bytes must fit the exact field bound")
            return
        }
        #expect(accepted.limitations == [valid] && accepted.fixtureObservation == nil)
        let failedLines = SkillCatalogManualGuideSectionsDisplay.lines(.unavailable, language: .english)
        #expect(failedLines == ["Structured guide details unavailable"])
    }

    private func sections(observation: [String: String]? = nil) -> [String: Any] {
        var result: [String: Any] = [
            "limitations": ["Local example only"], "qualityChecks": ["Check the geometry"],
            "example": "Measure a synthetic wrapping label"
        ]
        if let observation { result["fixtureObservation"] = observation }
        return result
    }

    private func fixtureEdition(_ version: String, sections: Any? = nil) -> [String: Any] {
        var result: [String: Any] = [
            "id": "manual-fixture-guide", "version": version, "name": "Fixture guide",
            "description": "Local data", "category": "Manual", "stackTags": ["swift"],
            "taskTags": ["line-wrapping"], "author": "Fixture editor", "editedAt": "2024-01-02"
        ]
        if let sections { result["guideSections"] = sections }
        return result
    }

    private func fixtureDocument(_ editions: [[String: Any]]) throws -> SkillCatalogReferenceDocument {
        let json: [String: Any] = [
            "version": 2, "updatedAt": "2026-12-27", "mcpServers": [],
            "skills": [["id": "active-fixture", "name": "Active fixture",
                        "description": "Previously recorded", "category": "Catalog"]],
            "manualReferences": editions
        ]
        return try SkillCatalogReferenceDocument.decode(JSONSerialization.data(withJSONObject: json))
    }
}
