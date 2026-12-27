import Foundation
import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Reviewed versioned manual skill import transactions")
struct VersionedSkillImportTests {
    private let time = Date(timeIntervalSinceReferenceDate: 1_000.25)
    private let body = Data("# A synthetic drawing guide\nUse a bounded canvas.\n".utf8)
    private let secondBody = Data("# A second guide\nKeep test data local.\n".utf8)

    @Test("Identical imports are no-ops, versions share exact bytes, and only explicit head changes affect search")
    func duplicatesDeduplicationAndHeadCAS() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let v1 = edition(version: "1.0", sourceRevision: "rev-1", name: "First guide", head: .ifAbsent)
        let a = try #require(try db.importReviewedSkillEditions([v1], expectedGeneration: generation, importedAt: time).first)
        #expect(a.disposition == .inserted && a.selectedAsCurrent && a.headChanged)
        let initialRevision = try revision(connection)
        let changes = connection.totalChanges
        let retry = try #require(try db.importReviewedSkillEditions([v1], expectedGeneration: generation,
                                                                    importedAt: time.addingTimeInterval(2)).first)
        #expect(retry.editionID == a.editionID && retry.disposition == .alreadyPresent)
        #expect(retry.selectedAsCurrent && !retry.headChanged)
        let duplicateRevision = try revision(connection)
        #expect(connection.totalChanges == changes && duplicateRevision == initialRevision)
        #expect(try connection.scalar("SELECT imported_at FROM versioned_skill_edition WHERE edition_id=?", a.editionID)
                as? Double == time.timeIntervalSince1970)

        let v2 = edition(version: "2.0", sourceRevision: "rev-2", name: "Second edition", head: .keep)
        let b = try #require(try db.importReviewedSkillEditions([v2], expectedGeneration: generation, importedAt: time).first)
        #expect(b.editionID != a.editionID && b.disposition == .inserted && !b.selectedAsCurrent)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_guide") == 1)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_edition") == 2)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_body") == 1)
        #expect(try connection.scalar("SELECT rowid FROM versioned_skill_search") as? Int64 == a.editionID)
        let select = edition(version: "2.0", sourceRevision: "rev-2", name: "Second edition",
                             head: .replace(expectedEditionID: a.editionID))
        let selected = try #require(try db.importReviewedSkillEditions([select], expectedGeneration: generation).first)
        #expect(selected.disposition == .alreadyPresent && selected.headChanged && selected.selectedAsCurrent)
        #expect(try connection.scalar("SELECT rowid FROM versioned_skill_search") as? Int64 == b.editionID)
        #expect(try connection.scalar("SELECT edition_id FROM versioned_skill_head") as? Int64 == b.editionID)
        let selectedRevision = try revision(connection)
        let oldRetry = try #require(try db.importReviewedSkillEditions([v1], expectedGeneration: generation).first)
        #expect(!oldRetry.selectedAsCurrent && !oldRetry.headChanged)
        let selectionRetry = try #require(try db.importReviewedSkillEditions([select], expectedGeneration: generation).first)
        #expect(selectionRetry.selectedAsCurrent && !selectionRetry.headChanged)
        #expect(try revision(connection) == selectedRevision)
        #expect(try connection.scalar("SELECT edition_id FROM versioned_skill_head") as? Int64 == b.editionID)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_verification") == 0)
    }

    @Test("Seed-only duplicate import never restores cleared selection; explicit manual ifAbsent remains available")
    func seedHeadChoiceDoesNotReselectClearedDuplicate() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let seed = edition(version: "1.0", sourceRevision: "rev-1", name: "Seed", head: .ifAbsentOnInsert)
        let first = try #require(try db.importReviewedSkillEditions([seed], expectedGeneration: generation).first)
        #expect(first.disposition == .inserted && first.headChanged)
        try connection.run("DELETE FROM versioned_skill_head WHERE guide_id=?", "guide")
        let afterClear = try revision(connection)
        let changed = connection.totalChanges
        let duplicate = try #require(try db.importReviewedSkillEditions([seed], expectedGeneration: generation).first)
        #expect(duplicate.disposition == .alreadyPresent && !duplicate.selectedAsCurrent && !duplicate.headChanged)
        #expect(connection.totalChanges == changed)
        #expect(try revision(connection) == afterClear)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_head") == 0)
        let later = edition(version: "2.0", sourceRevision: "rev-2", name: "Later seed", head: .ifAbsentOnInsert)
        let importedLater = try #require(try db.importReviewedSkillEditions([later], expectedGeneration: generation).first)
        #expect(importedLater.disposition == .inserted && !importedLater.selectedAsCurrent && !importedLater.headChanged)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_edition") == 2)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_head") == 0)
        let explicit = edition(version: "1.0", sourceRevision: "rev-1", name: "Seed", head: .ifAbsent)
        let manual = try #require(try db.importReviewedSkillEditions([explicit], expectedGeneration: generation).first)
        #expect(manual.disposition == .alreadyPresent && manual.selectedAsCurrent && manual.headChanged)
        #expect(try connection.scalar("SELECT edition_id FROM versioned_skill_head") as? Int64 == first.editionID)
    }

    @Test("Conflicting source or version and stale head selection roll back the entire batch")
    func conflictsRollbackWithoutReplacing() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let original = edition(version: "1.0", sourceRevision: "rev-1", name: "Original", head: .ifAbsent)
        let first = try #require(try db.importReviewedSkillEditions([original], expectedGeneration: generation).first)
        let before = try revision(connection)
        let fresh = edition(guideID: "another", version: "1.0", sourceLocator: "local:another",
                            sourceRevision: "rev-other", name: "Must roll back", bodyData: secondBody, head: .ifAbsent)
        let sameVersionDifferentSource = edition(version: "1.0", sourceRevision: "other-rev", name: "Changed")
        let sameSourceDifferentGuide = edition(guideID: "foreign", version: "1.0", sourceRevision: "rev-1", name: "Other")
        let sameIdentityDifferentBody = edition(version: "1.0", sourceRevision: "rev-1", name: "Original", bodyData: secondBody)
        for conflict in [sameVersionDifferentSource, sameSourceDifferentGuide, sameIdentityDifferentBody] {
            #expect(throws: VersionedSkillImportError.identityConflict) {
                _ = try db.importReviewedSkillEditions([fresh, conflict], expectedGeneration: generation)
            }
            #expect(try revision(connection) == before)
            #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_guide") == 1)
            #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_body") == 1)
            #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_edition") == 1)
        }
        let staleSelection = edition(version: "2.0", sourceRevision: "new-rev", name: "Stale selection",
                                     head: .replace(expectedEditionID: first.editionID + 10))
        #expect(throws: VersionedSkillImportError.headConflict) {
            _ = try db.importReviewedSkillEditions([staleSelection], expectedGeneration: generation)
        }
        #expect(try revision(connection) == before)
        #expect(try connection.scalar("SELECT name FROM versioned_skill_edition") as? String == "Original")
        #expect(try connection.scalar("SELECT edition_id FROM versioned_skill_head") as? Int64 == first.editionID)
        #expect(try connection.scalar("SELECT rowid FROM versioned_skill_search") as? Int64 == first.editionID)
    }

    @Test("Unknown declarations remain nil and invalid bodies/digests are not imported")
    func rejectsInvalidBodiesAndKeepsUnknowns() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let reference = VersionedSkillImportEdition(guideID: "reference", versionLabel: "1", sourceOrigin: "local",
            sourceLocator: "local:reference", sourceRevision: "ref-1", licenseID: nil, licenseNotice: nil,
            name: "Reference only", summary: "Declared data only", category: "reference", tags: [], stack: nil,
            declaredRequirements: nil, content: .referenceOnly)
        let saved = try #require(try db.importReviewedSkillEditions([reference], expectedGeneration: generation).first)
        #expect(!saved.selectedAsCurrent)
        let unknownCount = try count(connection, """
            SELECT COUNT(*) FROM versioned_skill_edition WHERE author_declared IS NULL AND body_sha256 IS NULL
              AND license_id IS NULL AND license_notice IS NULL AND stack IS NULL AND declared_requirements IS NULL
            """)
        #expect(unknownCount == 1)
        let revisionBefore = try revision(connection)
        let emptyNoticeReference = VersionedSkillImportEdition(guideID: "empty-notice", versionLabel: "1",
            sourceOrigin: "local", sourceLocator: "local:empty", sourceRevision: "rev-empty", licenseID: nil, licenseNotice: "",
            name: "Unknown notice", summary: "Synthetic", category: "reference", tags: [], stack: nil,
            declaredRequirements: nil, content: .referenceOnly)
        let invalid = [
            emptyNoticeReference,
            edition(version: "1.0", sourceRevision: "rev-1", name: "Wrong digest", expectedDigest: String(repeating: "0", count: 64)),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Unknown license", license: "NOASSERTION"),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Missing notice", notice: nil),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Invalid bytes", bodyData: Data([0xff])),
            edition(version: "1.0", sourceRevision: "latest", name: "Moving revision"),
            edition(version: "1.0", sourceRevision: "rev-\0-1", name: "NUL identity"),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Origin userinfo",
                    sourceOrigin: "https://fixture:placeholder@example.invalid"),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Origin query",
                    sourceOrigin: "https://example.invalid?sample=placeholder"),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Origin fragment",
                    sourceOrigin: "https://example.invalid#placeholder"),
            edition(version: "1.0", sourceLocator: "https://fixture:placeholder@example.invalid/guide",
                    sourceRevision: "rev-1", name: "Locator userinfo"),
            edition(version: "1.0", sourceLocator: "https://example.invalid/guide?sample=placeholder",
                    sourceRevision: "rev-1", name: "Locator query"),
            edition(version: "1.0", sourceLocator: "https://example.invalid/guide#placeholder",
                    sourceRevision: "rev-1", name: "Locator fragment"),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Padded category", category: " drawing "),
            edition(version: "1.0", sourceRevision: "rev-1", name: "Multiline category", category: "drawing\nother")
        ]
        for candidate in invalid {
            #expect(throws: VersionedSkillImportError.invalidEdition(index: 0)) {
                _ = try db.importReviewedSkillEditions([candidate], expectedGeneration: generation)
            }
        }
        #expect(try revision(connection) == revisionBefore)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_edition") == 1)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_body") == 0)
    }

    @Test("Clean absolute source and symbolic bundle locator preserve exact supplied provenance")
    func cleanSourceLabelsRemainLiteral() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let origin = "github:fixture/repo"
        let selector = "Resources/Catalog/example.json#manualReferences[id=guide]"
        let symbolic = edition(version: "1.0", sourceLocator: selector, sourceRevision: "sha256:record", name: "Symbolic",
                               sourceOrigin: origin)
        let cleanURL = edition(guideID: "url", version: "1.0", sourceLocator: "https://example.invalid/guide",
                               sourceRevision: "rev-1", name: "URL", sourceOrigin: "https://example.invalid")
        let imported = try db.importReviewedSkillEditions([symbolic, cleanURL], expectedGeneration: generation)
        #expect(imported.count == 2)
        let id = try #require(imported.first?.editionID)
        #expect(try connection.scalar("SELECT source_origin FROM versioned_skill_edition WHERE edition_id=?", id) as? String == origin)
        #expect(try connection.scalar("SELECT source_locator FROM versioned_skill_edition WHERE edition_id=?", id) as? String == selector)
    }

    @Test("Evidence is explicit, exact-body-bound, idempotent and never inferred from import")
    func verificationBelongsToExactEditionAndDigest() throws {
        let db = DatabaseManager.createInMemory()
        let generation = try #require(db.startupReadReceipt)
        let connection = try #require(db.db)
        let a = try #require(try db.importReviewedSkillEditions(
            [edition(version: "1.0", sourceRevision: "rev-1", name: "Guide")], expectedGeneration: generation).first)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_verification") == 0)
        let digest = VersionedSkillCatalogIdentity.digest(body)
        func observation(_ hash: String) -> VersionedSkillVerificationObservation {
            .init(editionID: a.editionID, expectedBodySHA256: hash, checkKind: "fixture", environment: "synthetic test",
                  outcome: .inconclusive, observedAt: time, detail: "No compatibility claim")
        }
        #expect(throws: VersionedSkillImportError.invalidVerification) {
            _ = try db.recordVersionedSkillVerification(observation(String(repeating: "0", count: 64)),
                                                        expectedGeneration: generation)
        }
        let first = try db.recordVersionedSkillVerification(observation(digest), expectedGeneration: generation)
        let recordedRevision = try revision(connection)
        let repeatID = try db.recordVersionedSkillVerification(observation(digest), expectedGeneration: generation)
        let repeatRevision = try revision(connection)
        #expect(first == repeatID && repeatRevision == recordedRevision)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_verification") == 1)
        #expect(try connection.scalar("SELECT outcome FROM versioned_skill_verification") as? String == "inconclusive")
    }

    @Test("Old DB generation cannot import into a reopened connection")
    func staleGenerationRefused() throws {
        let db = DatabaseManager.createInMemory()
        let old = try #require(db.startupReadReceipt)
        db.disconnectForReset()
        db.reopenAfterReset()
        let fresh = try #require(db.startupReadReceipt)
        #expect(old != fresh)
        let candidate = edition(version: "1.0", sourceRevision: "rev-1", name: "New")
        #expect(throws: VersionedSkillImportError.staleGeneration) {
            _ = try db.importReviewedSkillEditions([candidate], expectedGeneration: old)
        }
        let connection = try #require(db.db)
        #expect(try count(connection, "SELECT COUNT(*) FROM versioned_skill_edition") == 0)
        #expect(try db.importReviewedSkillEditions([candidate], expectedGeneration: fresh).count == 1)
    }

    private func edition(guideID: String = "guide", version: String, sourceLocator: String = "local:guide",
                         sourceRevision: String, name: String, bodyData: Data? = nil, expectedDigest: String? = nil,
                         license: String? = "MIT", notice: String? = "Synthetic fixture notice\nNo external material.",
                         head: VersionedSkillImportHead = .keep, sourceOrigin: String = "local",
                         category: String = "drawing") -> VersionedSkillImportEdition {
        let data = bodyData ?? body
        return .init(guideID: guideID, versionLabel: version, sourceOrigin: sourceOrigin, sourceLocator: sourceLocator,
            sourceRevision: sourceRevision, licenseID: license, licenseNotice: notice, name: name, summary: "Synthetic guide",
            category: category, tags: ["drawing"], stack: [], declaredRequirements: [],
            content: .reviewedBody(markdownUTF8: data, expectedSHA256: expectedDigest ?? VersionedSkillCatalogIdentity.digest(data)), head: head)
    }

    private func count(_ connection: Connection, _ sql: String) throws -> Int64 {
        try #require(try connection.scalar(sql) as? Int64)
    }

    private func revision(_ connection: Connection) throws -> Int64 {
        try count(connection, "SELECT revision FROM versioned_skill_catalog_revision WHERE id=1")
    }
}
