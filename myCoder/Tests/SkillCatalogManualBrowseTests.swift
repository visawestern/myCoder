import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Manual skill catalog browse")
struct SkillCatalogManualBrowseTests {
    private let entries = [
        CatalogSkillItem(id: "swift-example", name: "SwiftUI layout", description: "macOS long text",
                         category: "Desktop", version: " 2.0 ", sourceRepo: " example/reference "),
        CatalogSkillItem(id: "web-static", name: "Static page", description: "HTML display",
                         category: "Web", version: "1.0", sourceRepo: "example/web"),
        CatalogSkillItem(id: "web-rendered", name: "Rendered page", description: "JavaScript display",
                         category: "Web", version: nil, sourceRepo: nil),
        CatalogSkillItem(id: "unclassified", name: "Unclassified", description: "Local sample",
                         category: " ", version: " ", sourceRepo: "  ")
    ]

    @Test("A manually typed stack query matches across displayed fields")
    func manualSearch() {
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: " swiftui  MACOS ", category: nil).map(\.id)
                == ["swift-example"])
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "static html", category: "Web").map(\.id)
                == ["web-static"])
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "javascript", category: "Web").map(\.id)
                == ["web-rendered"])
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "macOS", category: "Web").isEmpty)
    }

    @Test("Category browse preserves order, blanks and the distinction between filters")
    func categoryFilter() {
        #expect(SkillCatalogManualBrowseLogic.categories(entries) == ["Desktop", "Web"])
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: " ", category: nil) == entries)
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "", category: "Web").map(\.id)
                == ["web-static", "web-rendered"])
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "", category: "Missing").isEmpty)
        #expect(SkillCatalogManualBrowseLogic.filter(entries, query: "example/reference 2.0", category: nil).map(\.id)
                == ["swift-example"])
    }

    @Test("Missing version or source is unknown, never borrowed from another record")
    func declaredProvenance() {
        let known = SkillCatalogManualBrowseLogic.provenance(for: entries[0])
        #expect(known.version == "2.0")
        #expect(known.declaredSource == "example/reference")
        for entry in entries.suffix(2) {
            let unknown = SkillCatalogManualBrowseLogic.provenance(for: entry)
            #expect(unknown.version == nil)
            #expect(unknown.declaredSource == nil)
        }
        #expect(SkillCatalogManualBrowseLogic.nonEmpty(" ") == nil)
    }

    @Test("Reference labels distinguish the catalog date from a skill version and preserve unknown provenance")
    func exactReferenceMetadataLabels() throws {
        let inventory = SkillCatalogManualInventory(skills: entries, updatedAt: "2024-01-02")
        let cards = inventory.page(for: SkillCatalogManualBrowseSelection()).cards
        let known = try #require(cards.first { $0.id == "swift-example" })
        let unknown = try #require(cards.first { $0.id == "unclassified" })
        // Independent expectations pin the meaning and language of the exact
        // visible labels; no fallback from the inventory date into card data.
        let expected = [
            "en": ("Declared catalog update date", "Declared skill version", "Declared source", "Not recorded"),
            "ru": ("Заявленная дата обновления каталога", "Заявленная версия навыка", "Заявленный источник", "Не указано"),
            "es": ("Fecha declarada de actualización del catálogo", "Versión declarada de la habilidad", "Fuente declarada", "No registrado"),
            "fr": ("Date de mise à jour déclarée du catalogue", "Version déclarée de la compétence", "Source déclarée", "Non renseigné"),
            "de": ("Angegebenes Aktualisierungsdatum des Katalogs", "Angegebene Skill-Version", "Angegebene Quelle", "Nicht angegeben"),
            "zh": ("声明的目录更新日期", "声明的技能版本", "声明的来源", "未记录"),
            "ja": ("記載されたカタログの更新日", "記載されたスキルのバージョン", "記載された出典", "記載なし"),
            "ko": ("명시된 카탈로그 업데이트 날짜", "명시된 스킬 버전", "명시된 출처", "기록 없음"),
            "pt": ("Data declarada de atualização do catálogo", "Versão declarada da competência", "Fonte declarada", "Não registado"),
            "ar": ("تاريخ تحديث الفهرس المعلن", "إصدار المهارة المعلن", "المصدر المعلن", "غير مسجل"),
        ]
        var seen = Set<String>()
        for language in AppLanguage.allCases {
            let code = String(try #require(language.localeIdentifier.split(separator: "_").first))
            let (dateTitle, versionTitle, sourceTitle, absent) = try #require(expected[code])
            #expect(seen.insert(code).inserted)
            #expect(SkillCatalogReferenceMetadataDisplay.catalogDate(inventory.updatedAt, language: language)
                    == dateTitle + ": 2024-01-02")
            #expect(SkillCatalogReferenceMetadataDisplay.catalogDate(nil, language: language)
                    == dateTitle + ": " + absent)
            #expect(SkillCatalogReferenceMetadataDisplay.skillVersion(known.provenance, language: language)
                    == versionTitle + ": 2.0")
            #expect(SkillCatalogReferenceMetadataDisplay.declaredSource(known.provenance, language: language)
                    == sourceTitle + ": example/reference")
            #expect(SkillCatalogReferenceMetadataDisplay.skillVersion(unknown.provenance, language: language)
                    == versionTitle + ": " + absent)
            #expect(SkillCatalogReferenceMetadataDisplay.declaredSource(unknown.provenance, language: language)
                    == sourceTitle + ": " + absent)
        }
        #expect(seen == Set(expected.keys))
    }

    @Test("Manual pages of 5,000 and 20,000 cards have fixed slices and exact total counts",
          arguments: [5_000, 20_000])
    func largeManualPages(size: Int) {
        let records = syntheticRecords(size)
        let inventory = SkillCatalogManualInventory(skills: records, updatedAt: "fixture-date")
        var selection = SkillCatalogManualBrowseSelection()
        let limit = SkillCatalogManualInventory.pageSize
        let first = inventory.page(for: selection)
        #expect(inventory.invalidCount == 0)
        #expect(first.totalMatches == size && first.pageCount == size / limit)
        #expect(first.cards.map(\.id) == Array(records.prefix(limit)).map(\.id))
        #expect(first.firstDisplayed == 1 && first.lastDisplayed == limit)

        let middleIndex = first.pageCount / 2
        selection.selectPage(middleIndex, pageCount: first.pageCount)
        let middle = inventory.page(for: selection)
        #expect(middle.totalMatches == size && middle.cards.count <= limit)
        #expect(middle.cards.map(\.id)
                == Array(records[(middleIndex * limit)..<((middleIndex + 1) * limit)]).map(\.id))
        selection.selectPage(middleIndex + 1, pageCount: first.pageCount)
        let next = inventory.page(for: selection)
        #expect(next.totalMatches == size && next.cards.count == limit)
        #expect(Set(middle.cards.map(\.id)).isDisjoint(with: Set(next.cards.map(\.id))))

        selection.selectPage(Int.max, pageCount: Int.max) // Stale or invalid navigation request.
        let last = inventory.page(for: selection)
        #expect(last.pageIndex == first.pageCount - 1 && last.totalMatches == size)
        #expect(last.cards.map(\.id) == Array(records.suffix(limit)).map(\.id))
        #expect(last.lastDisplayed == size)
        selection.selectPage(Int.min, pageCount: first.pageCount)
        #expect(inventory.page(for: selection) == first)
    }

    @Test("Query and category reset paging and filtered final page has no gaps",
          arguments: [5_000, 20_000])
    func manualFilterResetsPage(size: Int) {
        let records = syntheticRecords(size)
        let inventory = SkillCatalogManualInventory(skills: records)
        var selection = SkillCatalogManualBrowseSelection()
        let limit = SkillCatalogManualInventory.pageSize
        selection.selectPage(8, pageCount: 10)
        selection.setQuery("swiftui  MACOS")
        #expect(selection.pageIndex == 0)
        let expected = (0..<size).filter { $0 % 3 == 0 }.map { "fixture-\($0)" }
        let first = inventory.page(for: selection)
        #expect(first.totalMatches == expected.count)
        #expect(first.cards.map(\.id) == Array(expected.prefix(limit)))

        selection.selectPage(1, pageCount: first.pageCount)
        selection.setQuery("swiftui  MACOS")
        #expect(selection.pageIndex == 1) // unchanged input should not jump.
        let second = inventory.page(for: selection)
        #expect(second.totalMatches == expected.count)
        #expect(second.cards.map(\.id) == Array(expected.dropFirst(limit).prefix(limit)))

        selection.selectPage(first.pageCount - 1, pageCount: first.pageCount)
        let last = inventory.page(for: selection)
        let offset = (last.pageCount - 1) * limit
        #expect(last.cards.map(\.id) == Array(expected.dropFirst(offset)))
        #expect(last.cards.count == expected.count - offset && last.lastDisplayed == expected.count)
        selection.setCategory("Web")
        #expect(selection.pageIndex == 0)
        let none = inventory.page(for: selection)
        #expect(none.cards.isEmpty && none.totalMatches == 0 && none.pageCount == 0)
        #expect(none.firstDisplayed == 0 && none.lastDisplayed == 0)
        selection.setQuery("")
        let web = inventory.page(for: selection)
        let expectedWeb = (0..<size).filter { $0 % 3 != 0 }.map { "fixture-\($0)" }
        #expect(web.totalMatches == expectedWeb.count)
        #expect(web.cards.map(\.id) == Array(expectedWeb.prefix(limit)))
    }

    @Test("Empty catalog, malformed card identities, conflicting duplicates and unknown metadata stay distinct")
    func invalidAndEmptyCards() {
        let records = [
            CatalogSkillItem(id: "duplicate", name: "First choice", description: "Fixture", category: "Unknown"),
            CatalogSkillItem(id: " duplicate ", name: "Conflicting choice", description: "Fixture", category: "Unknown"),
            CatalogSkillItem(id: " ", name: "Blank ID", description: "Fixture", category: "Unknown"),
            CatalogSkillItem(id: "blank-name", name: " ", description: "Fixture", category: "Unknown"),
            CatalogSkillItem(id: "allowed", name: "No metadata", description: "Fixture",
                             category: " ", version: " ", sourceRepo: nil),
            entries[0]
        ]
        let inventory = SkillCatalogManualInventory(skills: records, updatedAt: " ")
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        #expect(inventory.invalidCount == 4)
        #expect(inventory.updatedAt == nil && inventory.categories == ["Desktop"])
        #expect(page.cards.map(\.id) == ["allowed", "swift-example"])
        #expect(page.cards.first?.category == nil && page.cards.first?.provenance.version == nil)
        #expect(page.totalMatches == 2 && page.pageCount == 1)
        var selection = SkillCatalogManualBrowseSelection()
        selection.setCategory("Unknown")
        #expect(inventory.page(for: selection).totalMatches == 0)

        let empty = SkillCatalogManualInventory(skills: [])
        let emptyPage = empty.page(for: SkillCatalogManualBrowseSelection())
        #expect(empty.invalidCount == 0 && emptyPage.cards.isEmpty && emptyPage.totalMatches == 0)
        #expect(emptyPage.pageIndex == 0 && emptyPage.pageCount == 0)
    }

    @Test("The visible stored page stays coherent with explicit search and navigation")
    func cachedReferencePage() {
        let inventory = SkillCatalogManualInventory(skills: syntheticRecords(20_000),
                                                    updatedAt: "fixture-date")
        var state = SkillCatalogManualBrowseState(inventory: inventory)
        let initial = state.revision
        let first = state.page
        #expect(first.totalMatches == 20_000 && first.cards.count == 100)
        #expect(first == inventory.page(for: state.selection))

        state.setQuery("")
        state.setCategory(nil)
        state.selectPage(0, presentedRevision: initial)
        #expect(state.revision == initial && state.page == first)

        state.selectPage(8, presentedRevision: initial)
        #expect(state.page.pageIndex == 8 && state.page.firstDisplayed == 801)
        let oldControls = state.revision
        state.setQuery("SwiftUI macOS")
        let filtered = state.page
        #expect(filtered.totalMatches == 6_667 && filtered.pageIndex == 0)
        #expect(filtered.cards.map(\.id) == (0..<100).map { "fixture-\($0 * 3)" })
        #expect(state.selection.pageIndex == 0 && state.page == inventory.page(for: state.selection))

        let filteredRevision = state.revision
        state.selectPage(9, presentedRevision: oldControls)
        state.setQuery("SwiftUI macOS")
        #expect(state.page == filtered && state.revision == filteredRevision)
        state.selectPage(1, presentedRevision: filteredRevision)
        #expect(state.page.pageIndex == 1 && state.page == inventory.page(for: state.selection))
        #expect(state.page.cards.first?.id == "fixture-300")
        let oldFilteredControls = state.revision
        state.setCategory("Web")
        #expect(state.page.totalMatches == 0 && state.page.cards.isEmpty)
        let emptyPageRevision = state.revision
        state.selectPage(5, presentedRevision: oldFilteredControls)
        #expect(state.revision == emptyPageRevision && state.page.totalMatches == 0)
        state.setQuery("")
        #expect(state.page.totalMatches == 13_333 && state.page.pageIndex == 0)
        #expect(state.page.cards.first?.id == "fixture-1")
        #expect(state.page == inventory.page(for: state.selection))
    }

    @Test("Manual declared version is exact, keeps unknown distinct, and resets pages")
    func exactDeclaredVersionFilter() {
        let known = (0..<220).map { index in
            let name = index == 8 ? "Special fixture" : "Manual fixture"
            let category = index % 4 == 0 ? "Web" : "Desktop"
            let version = index % 2 == 0 ? " 1.0 " : "11.0"
            return CatalogSkillItem(id: "version-\(index)", name: name,
                                    description: "Fictional sample", category: category, version: version)
        }
        let unknown = [
            CatalogSkillItem(id: "blank-version", name: "Blank", description: "Fixture",
                             category: "Web", version: " \t "),
            CatalogSkillItem(id: "nil-version", name: "Missing", description: "Fixture", category: "Desktop")
        ]
        let inventory = SkillCatalogManualInventory(skills: known + unknown)
        #expect(inventory.declaredVersions == ["1.0", "11.0"])
        var state = SkillCatalogManualBrowseState(inventory: inventory)
        #expect(state.page.totalMatches == 222 && state.page.pageCount == 3)

        state.selectPage(2, presentedRevision: state.revision)
        let oldControls = state.revision
        state.setVersionFilter(.declared("1.0"))
        #expect(state.selection.pageIndex == 0 && state.page.totalMatches == 110 && state.page.pageCount == 2)
        let even = (0..<200).filter { $0 % 2 == 0 }.map { "version-\($0)" }
        #expect(state.page.cards.map(\.id) == even)

        state.selectPage(1, presentedRevision: oldControls)
        #expect(state.page.pageIndex == 0)
        state.selectPage(1, presentedRevision: state.revision)
        let tail = (200..<220).filter { $0 % 2 == 0 }.map { "version-\($0)" }
        #expect(state.page.cards.map(\.id) == tail)
        let unchanged = state.revision
        state.setVersionFilter(.declared("1.0"))
        #expect(state.revision == unchanged && state.page.pageIndex == 1)

        state.setVersionFilter(.declared("11.0"))
        #expect(state.page.pageIndex == 0 && state.page.totalMatches == 110)
        let odd = (0..<200).filter { $0 % 2 == 1 }.map { "version-\($0)" }
        #expect(state.page.cards.map(\.id) == odd)
        state.setVersionFilter(.declared("1.0"))
        state.setCategory("Web")
        #expect(state.page.pageIndex == 0 && state.page.totalMatches == 55)
        state.setQuery("special")
        #expect(state.page.cards.map(\.id) == ["version-8"])
        state.setVersionFilter(.unrecorded)
        #expect(state.page.totalMatches == 0)
        state.setQuery("")
        #expect(state.page.cards.map(\.id) == ["blank-version"])
        state.setCategory("Desktop")
        #expect(state.page.cards.map(\.id) == ["nil-version"])
        state.setVersionFilter(.all)
        state.setCategory(nil)
        #expect(state.page.totalMatches == 222)
        #expect(state.page.cards.map(\.id) == Array(known.prefix(100)).map(\.id))
    }

    @Test("Replacing inventory never reuses an earlier visible page or navigation revision")
    func replacedReferenceInventory() {
        let previous = SkillCatalogManualInventory(skills: syntheticRecords(200))
        var state = SkillCatalogManualBrowseState(inventory: previous)
        let previousControls = state.revision
        state.selectPage(1, presentedRevision: previousControls)
        let lastOldControls = state.revision

        let replacement = SkillCatalogManualInventory(skills: entries + syntheticRecords(200))
        state = SkillCatalogManualBrowseState(inventory: replacement)
        #expect(state.page.totalMatches == 204 && state.page.pageCount == 3)
        #expect(Array(state.page.cards.prefix(4)).map(\.id) == entries.map(\.id))
        let unknown = state.page.cards.first { $0.id == "unclassified" }
        #expect(unknown != nil && unknown?.provenance.version == nil)
        #expect(unknown?.provenance.declaredSource == nil)
        let replacementRevision = state.revision
        // Page 1 would be valid in the new inventory; rejecting it actually
        // demonstrates the stale-inventory receipt rather than a page clamp.
        state.selectPage(1, presentedRevision: previousControls)
        state.selectPage(1, presentedRevision: lastOldControls)
        #expect(state.revision == replacementRevision && state.page.pageIndex == 0)
        state.selectPage(Int.max, presentedRevision: replacementRevision)
        #expect(state.page.pageIndex == 2 && state.page.totalMatches == 204)
        #expect(state.page.cards.map(\.id) == (196..<200).map { "fixture-\($0)" })
        #expect(state.page.firstDisplayed == 201 && state.page.lastDisplayed == 204)
        state.setQuery("missing")
        #expect(state.page.cards.isEmpty && state.page.totalMatches == 0)
        #expect(state.page.pageCount == 0 && state.page.firstDisplayed == 0)
    }

    private func syntheticRecords(_ size: Int) -> [CatalogSkillItem] {
        (0..<size).map { index in
            CatalogSkillItem(
                id: "fixture-\(index)",
                name: index % 3 == 0 ? "SwiftUI fixture" : "Web fixture",
                description: index % 3 == 0 ? "macOS sample" : "HTML sample",
                category: index % 3 == 0 ? "Desktop" : "Web",
                version: "1.0", sourceRepo: "example/fixture"
            )
        }
    }

    @Test("The Storage reference uses its bundled JSON and never treats a missing bundle resource as an empty catalog")
    func bundledMetadata() throws {
        let actual = try #require(SkillCatalogReferenceBundleLogic.read(AgentResourceCatalog.catalogBundle))
        #expect(!actual.skills.isEmpty)

        // A synthetic empty bundle, not an installed skill path or user directory.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reference-fixture-\(UUID()).bundle")
        defer { try? FileManager.default.removeItem(at: root) } // Only the unique fixture bundle.
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents.appendingPathComponent("Resources"),
                                                withIntermediateDirectories: true)
        let plist: [String: String] = ["CFBundleIdentifier": "local.fixture.\(UUID())",
                                       "CFBundlePackageType": "BNDL"]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        let empty = try #require(Bundle(url: root))
        #expect(SkillCatalogReferenceBundleLogic.read(empty) == nil)
    }

    @Test("Provenance and unknown labels exist in every application language")
    func localizations() {
        let keys: [AppLocalizationKey] = [.locSkillCatalogCategory, .locSkillCatalogUpdated,
                                          .locSkillCatalogVersion, .locSkillCatalogSource,
                                          .locSkillCatalogNotRecorded, .locSkillCatalogVerificationNotRecorded,
                                          .locSkillCatalogReferenceOnly, .locSkillCatalogReferenceDescription,
                                          .locSkillCatalogMatches, .locSkillCatalogNoMatches,
                                          .locSkillCatalogReferenceUnavailable, .locSkillCatalogPageRange,
                                          .locSkillCatalogPreviousPage, .locSkillCatalogNextPage,
                                          .locSkillCatalogInvalidCards]
        let languages = ["en", "ru", "es", "fr", "de", "zh", "ja", "ko", "pt", "ar"]
        let table = AppLocalization.translationsPart3()
        for key in keys {
            #expect(Set(table[key.rawValue]?.keys.map { $0 } ?? []) == Set(languages))
            for language in AppLanguage.allCases {
                let text = AppLocalization.string(key, language: language)
                #expect(!text.isEmpty && text != key.rawValue)
            }
        }
    }
}
