import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Manual read-only reference revision comparison")
struct SkillCatalogReferenceHistoryTests {

    @Test("Bundled manual edition is comparable, not active or a claimed historical skill")
    func bundledNewManualEditionIsPassive() throws {
        let bundle = AgentResourceCatalog.catalogBundle
        let skillID = "verification-before-completion"
        let edition = "mycoder-manual-2026-12-25"
        let document = try #require(SkillCatalogReferenceBundleLogic.read(bundle))
        let active = try AgentResourceCatalog.loadBundled(bundle: bundle)
        #expect(document.catalog == active)
        let matches = active.skills.filter { $0.id == skillID }
        #expect(matches.count == 1)
        let skill = try #require(matches.first)
        #expect(skill.name == "Verification Before Completion")
        #expect(skill.description == "Verify the change by running/building before claiming it is done.")
        #expect(skill.category == "Workflow")
        #expect(skill.version == "1.0.0" && skill.sourceRepo == "obra/superpowers")
        #expect(skill.bundlePath == nil && skill.relatedMCPIds == nil && skill.dependencies == [])
        let originalMarkdown = """
        ---
        name: verification-before-completion
        description: Verify the change by running/building before claiming it is done.
        ---
        # Verification Before Completion

        Verify the change by running/building before claiming it is done.

        Plans and skills are reusable artifacts: keep them general, concrete, and side-effect-aware.
        """ + "\n"
        #expect(skill.embeddedMarkdown == originalMarkdown)
        #expect(!active.skills.contains { $0.id == edition || $0.version == edition })

        let inventory = SkillCatalogManualInventory(skills: document.skills, updatedAt: document.updatedAt,
                                                    referenceHistory: document.referenceHistory)
        var browser = SkillCatalogManualBrowseState(inventory: inventory)
        browser.setQuery(skillID)
        let card = try #require(browser.page.cards.first { $0.id == skillID })
        #expect(!inventory.declaredVersions.contains(edition))
        #expect(!card.referenceArchive.hasUnavailableRecords)
        let options = card.referenceArchive.pickerVersions(page: 0, first: .catalogEntry, second: .stored(edition))
        #expect(options.filter { $0.version == edition }.count == 1)
        let pair = try #require(card.compareVersions(.catalogEntry, .stored(edition)))
        #expect(pair.first.provenance.version == skill.version && pair.first.name == skill.name)
        #expect(pair.first.description == skill.description && pair.first.author == nil)
        #expect(pair.second.name == "myCoder: проверка перед отметкой «выполнено»")
        #expect(pair.second.provenance.version == edition && pair.second.category == "Ручная справка myCoder")
        #expect(pair.second.description.hasPrefix(
            "Новая ручная справка для myCoder. Это не архив старой версии и не обновление устанавливаемого навыка."))
        #expect(pair.second.provenance.declaredSource == "visawestern/myCoder @ 3a32d13e (docs/CODING_STANDARDS.md; docs/audit/myCoder-next-improvement-book.html)")
        #expect(pair.second.author == "OpenAI Dot" && pair.second.editedAt == "2026-12-25")
        #expect(pair.second.verifiedAt == nil && pair.second.provenance.declaredRequirements == nil)
    }
    @Test("Two explicitly stored versions compare their own metadata without altering the active catalog")
    func comparesStoredVersions() throws {
        let data = Data("""
        {
          "version":1,"updatedAt":"2026-01-02","skills":[
            {"id":"a","name":"Catalog entry","description":"Current","category":"Example","version":"3.0"}
          ],"mcpServers":[],
          "referenceHistory":[
            {"skillID":"a","version":"2.0","name":"Two","description":"Second","category":"Old",
             "sourceRepo":"fixture/source-2","dependencies":["Swift 6.2"],"author":"Author two",
             "editedAt":"2024-04-01","verifiedAt":"2024-04-05"},
            {"skillID":"a","version":"1.0","name":"One","description":"First","sourceRepo":"fixture/source-1",
             "dependencies":[],"editedAt":"2023-03-01"}
          ]
        }
        """.utf8)
        let active = try AgentResourceCatalog.load(from: data)
        let doc = try readOwnedReferenceBundle(data)
        #expect(doc.catalog == active)
        #expect(active.skills.map(\.id) == ["a"])
        let inventory = SkillCatalogManualInventory(skills: doc.skills, updatedAt: doc.updatedAt,
                                                    referenceHistory: doc.referenceHistory)
        let page = inventory.page(for: SkillCatalogManualBrowseSelection())
        #expect(page.totalMatches == 1)
        let card = try #require(page.cards.first)
        #expect(card.referenceArchive.versions.map(\.version) == ["2.0", "1.0"])
        #expect(!card.referenceArchive.hasUnavailableRecords)
        let result = card.compareVersions(.stored("2.0"), .stored("1.0"))
        let pair = try #require(result)
        #expect(pair.first.name == "Two" && pair.second.name == "One")
        #expect(pair.first.description == "Second" && pair.second.description == "First")
        #expect(pair.first.category == "Old" && pair.second.category == nil)
        #expect(pair.first.provenance.version == "2.0" && pair.second.provenance.version == "1.0")
        #expect(pair.first.provenance.declaredSource == "fixture/source-2")
        #expect(pair.second.provenance.declaredSource == "fixture/source-1")
        #expect(pair.first.provenance.declaredRequirements == ["Swift 6.2"])
        #expect(pair.second.provenance.declaredRequirements == [])
        #expect(pair.first.author == "Author two" && pair.second.author == nil)
        #expect(pair.first.editedAt == "2024-04-01" && pair.second.editedAt == "2023-03-01")
        #expect(pair.first.verifiedAt == "2024-04-05" && pair.second.verifiedAt == nil)
        let current = try #require(card.compareVersions(.catalogEntry, .stored("1.0")))
        #expect(current.first.provenance.version == "3.0")
        #expect(current.first.author == nil && current.first.editedAt == nil && current.first.verifiedAt == nil)
        #expect(card.compareVersions(.stored("2.0"), .stored("2.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("unknown")) == nil)
    }

    @Test("Large declared history gives bounded picker pages and retains exact selected off-page records")
    func boundedArchiveNavigation() throws {
        let history = (0..<205).map { index in
            ["skillID": "a", "version": "v\(index)", "name": "Stored", "description": "Own \(index)"]
        }
        let document: [String: Any] = [
            "version": 1, "updatedAt": "2026-01-02",
            "skills": [["id": "a", "name": "Current", "description": "Reference", "category": "Example"]],
            "mcpServers": [], "referenceHistory": history
        ]
        let data = try JSONSerialization.data(withJSONObject: document)
        let doc = try SkillCatalogReferenceDocument.decode(data)
        let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
        let card = try #require(inventory.page(for: SkillCatalogManualBrowseSelection()).cards.first)
        let archive = card.referenceArchive
        #expect(archive.pageCount == 3)
        #expect(archive.page(0).map(\.version) == (0..<100).map { "v\($0)" })
        #expect(archive.page(900).map(\.version) == (200..<205).map { "v\($0)" })
        let options = archive.pickerVersions(page: 2, first: .stored("v0"), second: .stored("v100"))
        #expect(options.map(\.version) == ["v200", "v201", "v202", "v203", "v204", "v0", "v100"])
        let selected = try #require(card.compareVersions(.stored("v0"), .stored("v100")))
        #expect(selected.first.description == "Own 0")
        #expect(selected.second.description == "Own 100")
        #expect(archive.pickerVersions(page: 0, first: .stored("v0"), second: .stored("v0")).count == 100)
    }

    @Test("Missing or invalid history leaves the current catalog visible and never creates versions")
    func missingAndMalformedHistory() throws {
        let prefix = """
        {"version":1,"updatedAt":"2026-01-02","skills":[
          {"id":"a","name":"Current","description":"Reference","category":"Example","version":"3.0"}
        ],"mcpServers":[]
        """
        for (suffix, unavailable) in [("}", false), (",\"referenceHistory\":[]}", false),
            (",\"referenceHistory\":[{\"skillID\":12}]}", true)] {
            let data = Data((prefix + suffix).utf8)
            let doc = try SkillCatalogReferenceDocument.decode(data)
            let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
            let page = inventory.page(for: SkillCatalogManualBrowseSelection())
            let card = try #require(page.cards.first)
            #expect(page.totalMatches == 1)
            #expect(card.provenance.version == "3.0")
            #expect(card.referenceArchive.versions.isEmpty)
            #expect(card.referenceArchive.hasUnavailableRecords == unavailable)
            #expect(card.compareVersions(.catalogEntry, .stored("1.0")) == nil)
        }
    }

    @Test("Ambiguous, current-version, foreign or Unicode-alias records cannot become a comparison")
    func rejectsAmbiguousAndForeignVersions() throws {
        let data = Data("""
        {
          "version":1,"updatedAt":"2026-01-02","skills":[
            {"id":"caf\u{00e9}","name":"Current","description":"Reference","category":"Example","version":"3.0"}
          ],"mcpServers":[],
          "referenceHistory":[
            {"skillID":"caf\u{00e9}","version":"2.0","name":"Duplicate one","description":"A"},
            {"skillID":"caf\u{00e9}","version":"2.0","name":"Duplicate two","description":"B"},
            {"skillID":"caf\u{00e9}","version":"3.0","name":"Current collision","description":"C"},
            {"skillID":"cafe\u{0301}","version":"1.0","name":"Foreign alias","description":"D"},
            {"skillID":"other","version":"1.1","name":"Foreign","description":"E"},
            {"skillID":"caf\u{00e9}","version":"v\u{00e9}","name":"Good","description":"Own"},
            {"skillID":"caf\u{00e9}","version":"  ","name":"Missing version","description":"F"},
            {"skillID":"caf\u{00e9}","version":"invalid\\u0000","name":"Control tag","description":"G"}
          ]
        }
        """.utf8)
        let doc = try SkillCatalogReferenceDocument.decode(data)
        let inventory = SkillCatalogManualInventory(skills: doc.skills, referenceHistory: doc.referenceHistory)
        let card = try #require(inventory.page(for: SkillCatalogManualBrowseSelection()).cards.first)
        #expect(card.referenceArchive.versions.map(\.version) == ["v\u{00e9}"])
        #expect(card.referenceArchive.hasUnavailableRecords)
        #expect(card.compareVersions(.catalogEntry, .stored("2.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("3.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("1.0")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("1.1")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("ve\u{0301}")) == nil)
        #expect(card.compareVersions(.catalogEntry, .stored("invalid\u{0000}")) == nil)
        let valid = try #require(card.compareVersions(.catalogEntry, .stored("v\u{00e9}")))
        #expect(valid.second.name == "Good")
    }

    private func readOwnedReferenceBundle(_ data: Data) throws -> SkillCatalogReferenceDocument {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("reference-history-fixture-\(UUID()).bundle")
        defer { try? FileManager.default.removeItem(at: root) } // Only this unique test fixture.
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let resources = contents.appendingPathComponent("Resources", isDirectory: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "local.reference.history.\(UUID())", "CFBundlePackageType": "BNDL"
        ], format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        try data.write(to: resources.appendingPathComponent("agent_resource_catalog.json"))
        let bundle = try #require(Bundle(url: root))
        let read = SkillCatalogReferenceBundleLogic.read(bundle)
        return try #require(read)
    }
}
