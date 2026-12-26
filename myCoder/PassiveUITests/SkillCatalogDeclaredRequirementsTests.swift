import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Declared catalog requirements in the passive reference page")
struct SkillCatalogDeclaredRequirementsTests {
    @Test("Real bundled active-card metadata preserves absent, empty and listed requirements")
    func bundledActiveCardDeclarationsStayLiteral() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active)
        #expect(active.skills.count == 52 && active.mcpServers.count == 26)

        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
            referenceHistory: document.referenceHistory, manualReferences: document.manualReferences)
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        let cards = page.cards.filter { $0.manualReference == nil }
        try #require(inventory.catalogEntryCount == 52)
        try #require(cards.map(\.id) == active.skills.map(\.id))

        // These are only literal catalog declarations, never dependency probes.
        var absent = 0
        var empty = 0
        var listed = 0
        for (item, card) in zip(active.skills, cards) {
            let requirements = item.dependencies
            #expect(card.provenance.declaredRequirements == requirements)
            #expect(card.provenance.version == item.version)
            #expect(card.provenance.declaredSource == item.sourceRepo)

            let english: String
            let russian: String
            if let requirements {
                if requirements.isEmpty {
                    empty += 1
                    english = "None listed"
                    russian = "Не перечислены"
                } else {
                    listed += 1
                    english = requirements.joined(separator: ", ")
                    russian = english
                }
            } else {
                absent += 1
                english = "Not recorded"
                russian = "Не указано"
            }
            #expect(SkillCatalogReferenceMetadataDisplay.declaredRequirements(card.provenance, language: .english)
                    == "Declared requirements: " + english)
            #expect(SkillCatalogReferenceMetadataDisplay.declaredRequirements(card.provenance, language: .russian)
                    == "Заявленные требования: " + russian)
        }
        #expect(absent == 6 && empty == 38 && listed == 8)
    }

    @Test("Actual decoded page distinguishes declared labels, explicit empty and unknown")
    func pagePreservesDeclaration() throws {
        let data = Data("""
        {
          "version": 1, "updatedAt": "2026-04-05",
          "skills": [
            {"id":"declared","name":"Fixture","description":"Reference","category":"Example",
             "dependencies":["  Swift 6.2  "," macOS 26"],"relatedMCPIds":["unrelated-fixture"]},
            {"id":"empty","name":"Fixture","description":"Reference","category":"Example","dependencies":[]},
            {"id":"absent","name":"Fixture","description":"Reference","category":"Example"},
            {"id":"null","name":"Fixture","description":"Reference","category":"Example","dependencies":null},
            {"id":"blank","name":"Fixture","description":"Reference","category":"Example","dependencies":["  "]},
            {"id":"mixed","name":"Fixture","description":"Reference","category":"Example",
             "dependencies":["Swift 6.2","  "]}
          ],
          "mcpServers": []
        }
        """.utf8)
        let catalog = try AgentResourceCatalog.load(from: data)
        let inventory = SkillCatalogManualInventory(skills: catalog.skills, updatedAt: catalog.updatedAt)
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        #expect(page.totalMatches == 6 && page.cards.count == 6)
        let cards = Dictionary(uniqueKeysWithValues: page.cards.map { ($0.id, $0.provenance) })
        let declared = try #require(cards["declared"])
        #expect(declared.declaredRequirements == ["Swift 6.2", "macOS 26"])
        let empty = try #require(cards["empty"])
        #expect(empty.declaredRequirements == [])
        for id in ["absent", "null", "blank", "mixed"] {
            let unknown = try #require(cards[id])
            #expect(unknown.declaredRequirements == nil)
        }
        // The catalog's data remains unchanged; no installation or capability check.
        #expect(catalog.skills[0].dependencies == ["  Swift 6.2  ", " macOS 26"])
        #expect(catalog.skills[0].relatedMCPIDs == ["unrelated-fixture"])
    }

    @Test("Manual requirement search follows exact page order, category and declared version")
    func searchesDeclaredRequirementTextOnly() {
        let records = (0..<205).map { index in
            let requirements: [String]? = index < 203 ? ["Swift 6.2"] : (index == 203 ? ["Swift 6.2", "  "] : nil)
            return CatalogSkillItem(id: "fixture-\(index)", name: "Reference", description: "Description",
                                    category: index.isMultiple(of: 2) ? "A" : "B",
                                    relatedMCPIds: ["unrelated-fixture"],
                                    version: index.isMultiple(of: 3) ? "1.0" : "2.0",
                                    dependencies: requirements)
        }
        let expected = (0..<203).map { "fixture-\($0)" }
        var state = SkillCatalogManualBrowseState(inventory: SkillCatalogManualInventory(skills: records))
        state.setQuery("  swift  6.2 ")
        #expect(state.page.totalMatches == 203 && state.page.pageCount == 3)
        #expect(state.page.cards.map(\.id) == Array(expected.prefix(100)))
        #expect(SkillCatalogManualBrowseLogic.filter(records, query: "swift 6.2", category: nil).map(\.id)
                == expected)

        let oldRevision = state.revision
        state.selectPage(2, presentedRevision: oldRevision)
        #expect(state.page.cards.map(\.id) == Array(expected.suffix(3)))
        state.setVersionFilter(.declared("1.0"))
        #expect(state.page.pageIndex == 0 && state.page.totalMatches == 68)
        state.setCategory("A")
        let combined = (0..<203).filter { $0.isMultiple(of: 6) }.map { "fixture-\($0)" }
        #expect(state.page.cards.map(\.id) == combined)
        #expect(state.page.totalMatches == 34)
        state.selectPage(2, presentedRevision: oldRevision)
        #expect(state.page.pageIndex == 0 && state.page.cards.map(\.id) == combined)

        // Unknown, malformed or unrelated management data is not searchable
        // as a declared requirement or as inferred compatibility.
        state.setVersionFilter(.all)
        state.setCategory(nil)
        state.setQuery("unrelated-fixture")
        #expect(state.page.totalMatches == 0)
        state.setQuery("not recorded")
        #expect(state.page.totalMatches == 0)
        state.setQuery("macOS")
        #expect(state.page.totalMatches == 0)
    }

    @Test("The actual visible label distinguishes three meanings in every configured language")
    func exactLocalizedLabels() throws {
        let items = [
            CatalogSkillItem(id: "declared", name: "Fixture", description: "Reference",
                             category: "Example", dependencies: ["Swift 6.2", "macOS 26"]),
            CatalogSkillItem(id: "empty", name: "Fixture", description: "Reference",
                             category: "Example", dependencies: []),
            CatalogSkillItem(id: "absent", name: "Fixture", description: "Reference", category: "Example")
        ]
        let cards = SkillCatalogManualInventory(skills: items).page(for: SkillCatalogManualBrowseSelection()).cards
        try #require(cards.count == 3)
        let expected = [
            "en": ("Declared requirements", "None listed", "Not recorded"),
            "ru": ("Заявленные требования", "Не перечислены", "Не указано"),
            "es": ("Requisitos declarados", "Ninguno enumerado", "No registrado"),
            "fr": ("Prérequis déclarés", "Aucun indiqué", "Non renseigné"),
            "de": ("Angegebene Anforderungen", "Keine aufgeführt", "Nicht angegeben"),
            "zh": ("声明的要求", "未列出任何要求", "未记录"),
            "ja": ("記載された要件", "列挙なし", "記載なし"),
            "ko": ("명시된 요구 사항", "나열된 항목 없음", "기록 없음"),
            "pt": ("Requisitos declarados", "Nenhum listado", "Não registado"),
            "ar": ("المتطلبات المعلنة", "لا توجد متطلبات مدرجة", "غير مسجل")
        ]
        var seen = Set<String>()
        for language in AppLanguage.allCases {
            let localeCode = try #require(language.localeIdentifier.split(separator: "_").first)
            let code = String(localeCode)
            let (title, empty, unknown) = try #require(expected[code])
            #expect(seen.insert(code).inserted)
            #expect(SkillCatalogReferenceMetadataDisplay.declaredRequirements(cards[0].provenance, language: language)
                    == title + ": Swift 6.2, macOS 26")
            #expect(SkillCatalogReferenceMetadataDisplay.declaredRequirements(cards[1].provenance, language: language)
                    == title + ": " + empty)
            #expect(SkillCatalogReferenceMetadataDisplay.declaredRequirements(cards[2].provenance, language: language)
                    == title + ": " + unknown)
        }
        #expect(seen == Set(expected.keys))
    }
}
