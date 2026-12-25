import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Declared catalog requirements in the passive reference page")
struct SkillCatalogDeclaredRequirementsTests {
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
