import Testing
import MyCoderStorage
@testable import MyCoderUI

@Suite("Skills settings opens metadata first")
struct SkillLibraryWarmBrowsePolicyTests {
    @Test("Populated and filtered SQLite shelves never request bundle preparation")
    func populatedAndFiltered() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let query = try #require(SkillCatalogSearchDraft().query)
        let entry = VersionedSkillImportEdition(guideID: "warm-fixture", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:fixture", sourceRevision: "r1",
            licenseID: nil, licenseNotice: nil, name: "Synthetic warm record", summary: "Stored metadata",
            category: "local", tags: [], stack: nil, declaredRequirements: nil, content: .referenceOnly, head: .ifAbsent)
        _ = try db.importReviewedSkillEditions([entry], expectedGeneration: generation)
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        var policy = SkillLibraryWarmBrowsePolicy()
        #expect(page.hits.map(\.guideID) == ["warm-fixture"])
        let populatedProbe = policy.shouldProbe(for: page)
        #expect(!populatedProbe)
        var unrelated = SkillCatalogSearchDraft()
        unrelated.text = "nonexistent"
        let unrelatedQuery = try #require(unrelated.query)
        let result = try db.searchVersionedSkills(unrelatedQuery, expectedGeneration: generation)
        let filtered = try #require(result)
        #expect(filtered.hits.isEmpty)
        let filteredProbe = policy.shouldProbe(for: filtered)
        #expect(!filteredProbe)
        var filteredFirst = SkillLibraryWarmBrowsePolicy()
        let firstFilteredProbe = filteredFirst.shouldProbe(for: filtered)
        #expect(!firstFilteredProbe)
    }

    @Test("Only the first empty unfiltered page allows the previously approved bundled preparation")
    func newLibrary() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let query = try #require(SkillCatalogSearchDraft().query)
        let empty = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        #expect(empty.hits.isEmpty)
        var policy = SkillLibraryWarmBrowsePolicy()
        let firstProbe = policy.shouldProbe(for: empty)
        #expect(firstProbe)
        let repeatedProbe = policy.shouldProbe(for: empty)
        #expect(!repeatedProbe)
    }

    @Test("No visible heads does not let a populated database replay bundled files")
    func hiddenOrUnselectedGuide() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let query = try #require(SkillCatalogSearchDraft().query)
        let before = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        #expect(try db.versionedSkillCatalogIsEmpty(expectedGeneration: generation, expectedRevision: before.catalogRevision))
        let unselected = VersionedSkillImportEdition(guideID: "unselected-fixture", versionLabel: "1",
            sourceOrigin: "synthetic", sourceLocator: "local:unselected", sourceRevision: "r1",
            licenseID: nil, licenseNotice: nil, name: "Stored original edition", summary: "Unselected",
            category: "local", tags: [], stack: nil, declaredRequirements: nil, content: .referenceOnly, head: .keep)
        _ = try db.importReviewedSkillEditions([unselected], expectedGeneration: generation)
        let hidden = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        #expect(hidden.hits.isEmpty)
        #expect(try db.versionedSkillCatalogIsEmpty(expectedGeneration: generation,
                                                    expectedRevision: hidden.catalogRevision) == false)
        #expect(try db.versionedSkillCatalogIsEmpty(expectedGeneration: generation,
                                                    expectedRevision: before.catalogRevision) == false)
    }
}
