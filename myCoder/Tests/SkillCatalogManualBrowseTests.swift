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
                                          .locSkillCatalogReferenceUnavailable]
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
