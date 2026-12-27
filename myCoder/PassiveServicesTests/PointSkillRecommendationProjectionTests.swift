import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderServices

@Suite("Pure supplied point skill references")
struct PointSkillRecommendationProjectionTests {
    private typealias Projection = PointSkillRecommendationProjection
    private let prompt = "Check the wrapping of two synthetic ordinary labels."
    private let time = Date(timeIntervalSince1970: 1_700_000_000)
    private let scene = UUID()
    private let selection = UUID()
    private let feed = UUID()
    private let catalog = UUID()
    private let storageRevision: Int64 = 12

    @Test("Supplied score order remains stable and selection stays within exact metadata and reference limits")
    func stableBoundedOrder() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let hits = (0..<9).map { hit(id: Int64($0 + 1), guide: "fixture-\($0)") }
        let candidates = hits.enumerated().map { candidate($0.element, position: $0.offset) }
        let notes = try hits.map { try note(owner, for: $0) }
        let excluded: Set<Projection.Edition> = [try #require(Projection.Edition(hit: hits[1]))]
        let first = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, Array(candidates.reversed())), reviewedNotes: notes,
            exclusions: .init(owner: owner, editions: excluded)))
        let second = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, candidates), reviewedNotes: Array(notes.reversed()),
            exclusions: .init(owner: owner, editions: excluded)))
        let expected: [Projection.Disposition] = [.locallySelected, .excludedByUser, .locallySelected,
                                                  .locallySelected, .metadataOnly]
        #expect(first.recommendations.map(\.edition.editionID) == [1, 2, 3, 4, 5])
        #expect(first.recommendations.map(\.disposition) == expected)
        #expect(second.recommendations.map(\.edition) == first.recommendations.map(\.edition))
        #expect(second.recommendations.map(\.disposition) == expected)
        #expect(first.recommendations.compactMap(\.referenceNote?.editorialID) ==
                [notes[0].editorialID, notes[2].editorialID, notes[3].editorialID])
        #expect(first.projectedReferenceBytes == 3 * notes[0].text.utf8.count)
        #expect(first.projectedReferenceBytes <= Projection.maximumTotalReferenceBytes)
        #expect(first.omittedCandidateCount == 4)
        #expect(first.recommendations.first?.edition.sourceRevision == hits[0].sourceRevision)
        #expect(first.recommendations.first?.edition.bodySHA256 == hits[0].bodySHA256)
        #expect(first.recommendations.first?.rank == hits[0].rank)
        #expect(first.recommendations.compactMap(\.referenceNote?.text).allSatisfy { !$0.contains("Imported") })
        #expect(first.owner == owner)
    }

    @Test("Exact edition and review note identities do not normalize Unicode or carry an old selection into a newer edition")
    func exactVersionAndExclusion() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let nfc = "guide-Caf\u{e9}", nfd = "guide-Cafe\u{301}"
        #expect(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        let a = hit(id: 10, guide: nfc)
        let b = hit(id: 11, guide: nfd)
        let old = hit(id: 12, guide: "guide-versioned", version: "1.0", isCurrent: false)
        let new = hit(id: 13, guide: "guide-versioned", version: "1.1")
        let notes = try [a, b, old].map { try note(owner, for: $0) }
        let aEdition = try #require(Projection.Edition(hit: a))
        let bEdition = try #require(Projection.Edition(hit: b))
        #expect(aEdition != bEdition)
        let excluded: Set<Projection.Edition> = [aEdition, try #require(Projection.Edition(hit: old))]
        let result = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, [a, b, old, new].enumerated().map { candidate($0.element, position: $0.offset) }),
            reviewedNotes: notes, exclusions: .init(owner: owner, editions: excluded)))
        #expect(result.recommendations.map(\.edition.editionID) == [10, 11, 13])
        #expect(result.recommendations.map(\.disposition) == [.excludedByUser, .locallySelected, .metadataOnly])
        #expect(result.recommendations.compactMap(\.referenceNote?.editorialID) == [notes[1].editorialID])
        #expect(result.recommendations.last?.edition.versionLabel == "1.1")
        #expect(result.omittedCandidateCount == 1)
    }

    @Test("Ambiguous metadata identities, unknown digest and non-scored items cannot produce a recommendation")
    func ambiguousMetadata() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let duplicate = hit(id: 20, guide: "duplicate-edition")
        let bad1 = hit(id: 21, guide: "same-ordinal-a")
        let bad2 = hit(id: 22, guide: "same-ordinal-b")
        let conflict = hit(id: 23, guide: "same-current", version: "1")
        let conflict2 = hit(id: 24, guide: "same-current", version: "2")
        let unknown = hit(id: 25, guide: "digest-unknown", includeDigest: false)
        let missingRank = hit(id: 26, guide: "no-score", includeRank: false)
        let stale = hit(id: 27, guide: "only-archived", isCurrent: false)
        let good = hit(id: 28, guide: "safe-good")
        let values = [candidate(duplicate, position: 0), candidate(duplicate, position: 1),
            candidate(bad1, position: 2), candidate(bad2, position: 2), candidate(conflict, position: 3),
            candidate(conflict2, position: 4), candidate(unknown, position: 5), candidate(missingRank, position: 6),
            candidate(stale, position: 7), candidate(good, position: 8)]
        let goodNote = try note(owner, for: good)
        let result = try #require(Projection.project(captured: owner, current: owner, scored: batch(owner, values),
            reviewedNotes: [goodNote, try note(owner, for: stale)]))
        #expect(result.recommendations.map(\.edition.editionID) == [27, 28])
        #expect(result.recommendations.map(\.disposition) == [.outdated, .locallySelected])
        #expect(result.recommendations.first?.referenceNote == nil)
        #expect(result.omittedCandidateCount == 8)
    }

    @Test("An imported summary, flawed digest, unsafe note shape or absent license never become selected reference bytes")
    func referenceRefusals() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let a = hit(id: 30, guide: "no-approval")
        let b = hit(id: 31, guide: "ambiguous-review")
        let c = hit(id: 32, guide: "wrong-note-digest")
        let d = hit(id: 33, guide: "command-shape")
        let e = hit(id: 34, guide: "unknown-license", license: nil)
        let bNote = try note(owner, for: b)
        let badDigest = try note(owner, for: c, digestOverride: String(repeating: "0", count: 64))
        let commandShape = try note(owner, for: d, text: "Run a sample command.")
        let values = [a, b, c, d, e].enumerated().map { candidate($0.element, position: $0.offset) }
        let result = try #require(Projection.project(captured: owner, current: owner, scored: batch(owner, values),
            reviewedNotes: [bNote, bNote, badDigest, commandShape, try note(owner, for: e)]))
        #expect(result.recommendations.map(\.disposition) == Array(repeating: .metadataOnly, count: 5))
        #expect(result.recommendations.compactMap(\.referenceNote).isEmpty)
        #expect(result.projectedReferenceBytes == 0)
        #expect(result.recommendations.last?.licenseID == nil)
    }

    @Test("Only independently supplied matching compatibility and bounded UTF-8 note bytes can select a reference")
    func compatibilityAndByteLimit() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let unknown = hit(id: 40, guide: "unknown-stack")
        let incompatible = hit(id: 41, guide: "wrong-stack")
        let large = hit(id: 42, guide: "oversized-note")
        let boundary = hit(id: 43, guide: "boundary-note")
        let sameID = hit(id: 44, guide: "different-source")
        let otherSource = hit(id: 44, guide: "different-source", sourceLocator: "https://example.invalid/other")
        // Same Swift character count would not establish the byte limit.
        let full = String(repeating: "я", count: 1_024)
        let tooLarge = full + "!"
        #expect(full.utf8.count == Projection.maximumReferenceBytes)
        #expect(tooLarge.utf8.count == Projection.maximumReferenceBytes + 1)
        let values = [candidate(unknown, position: 0, compatibility: .unknown),
            candidate(incompatible, position: 1, compatibility: .incompatible),
            candidate(large, position: 2), candidate(boundary, position: 3), candidate(sameID, position: 4)]
        let notes = [try note(owner, for: unknown), try note(owner, for: incompatible), try note(owner, for: large, text: tooLarge),
                     try note(owner, for: boundary, text: full), try note(owner, for: otherSource)]
        let result = try #require(Projection.project(captured: owner, current: owner, scored: batch(owner, values), reviewedNotes: notes))
        #expect(result.recommendations.map(\.disposition) ==
                [.unknownCompatibility, .incompatible, .metadataOnly, .locallySelected, .metadataOnly])
        #expect(result.projectedReferenceBytes == Projection.maximumReferenceBytes)
        #expect(result.recommendations.compactMap(\.referenceNote?.text) == [full])
        let bulk = (0..<4).map { hit(id: Int64(200 + $0), guide: "reference-budget-\($0)") }
        let bulkNotes = try bulk.map { try note(owner, for: $0, text: full) }
        let bulkResult = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, bulk.enumerated().map { candidate($0.element, position: $0.offset) }),
            reviewedNotes: bulkNotes))
        #expect(bulkResult.recommendations.map(\.disposition) ==
                [.locallySelected, .locallySelected, .locallySelected, .metadataOnly])
        #expect(bulkResult.projectedReferenceBytes == 6_144)
        let wrongReceipt = try note(owner, for: bulk[0], text: full, revisionOverride: owner.catalogRevision + 1)
        let noFutureNote = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, [candidate(bulk[0], position: 0)]), reviewedNotes: [wrongReceipt]))
        #expect(noFutureNote.recommendations.first?.disposition == .metadataOnly)
    }

    @Test("Exact reviewed source identifiers remain available but credential-bearing source identities and oversized revisions are refused")
    func sourceIdentityBoundary() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let valid = hit(id: 45, guide: "valid-source",
            sourceLocator: "Resources/Catalog/catalog.json#manualReferences[id=valid-source]",
            sourceOrigin: "github:synthetic/fixture")
        let unsafe = [
            hit(id: 46, guide: "bad-origin-user",
                sourceOrigin: "https://placeholder@sample.invalid/repo"),
            hit(id: 47, guide: "bad-origin-query",
                sourceOrigin: "https://example.invalid/repo?fixture=redacted"),
            hit(id: 48, guide: "bad-locator-query",
                sourceLocator: "https://example.invalid/repo?fixture=redacted"),
            hit(id: 49, guide: "bad-revision", sourceRevision: String(repeating: "x", count: 1_025)),
            hit(id: 51, guide: "bad-origin-namespace", sourceOrigin: "github:fixture:placeholder")
        ]
        #expect(unsafe.allSatisfy { Projection.Edition(hit: $0) == nil })
        let values = ([valid] + unsafe).enumerated().map { candidate($0.element, position: $0.offset) }
        let result = try #require(Projection.project(captured: owner, current: owner, scored: batch(owner, values),
            reviewedNotes: [try note(owner, for: valid)]))
        #expect(result.recommendations.map(\.edition.editionID) == [45])
        #expect(result.recommendations.first?.edition.sourceOrigin == valid.sourceOrigin)
        #expect(result.recommendations.first?.edition.sourceLocator == valid.sourceLocator)
        #expect(result.recommendations.first?.disposition == .locallySelected)
    }

    @Test("Uncertain request ownership, ordinary mode or a retired visit refuse the pure projection")
    func requestOwnerRefusals() throws {
        let db = DatabaseManager.createInMemory()
        let owner = try makeOwner(db)
        let stale = try makeOwner(db, selectionVisit: UUID())
        let changedCatalog = try makeOwner(db, catalogPresentationRevision: UUID())
        let changedStorageRevision = try makeOwner(db, catalogRevision: storageRevision + 1)
        let otherDB = DatabaseManager.createInMemory()
        let replaced = try makeOwner(otherDB)
        let wrongMode = try makeOwner(db, mode: .orchestrator)
        let hits = [candidate(hit(id: 50, guide: "only-fixture"), position: 0)]
        #expect(Projection.project(captured: owner, current: nil, scored: batch(owner, hits), reviewedNotes: []) == nil)
        for other in [stale, changedCatalog, changedStorageRevision, replaced, wrongMode] {
            #expect(Projection.project(captured: owner, current: other, scored: batch(owner, hits), reviewedNotes: []) == nil)
        }
        #expect(Projection.project(captured: owner, current: owner, scored: batch(stale, hits),
            reviewedNotes: []) == nil)
        let staleGeneration = Projection.ScoredBatch(owner: owner, searchGeneration: replaced.generation,
            searchCatalogRevision: owner.catalogRevision, candidates: hits)
        #expect(Projection.project(captured: owner, current: owner, scored: staleGeneration,
            reviewedNotes: []) == nil)
        let staleRevision = Projection.ScoredBatch(owner: owner, searchGeneration: owner.generation,
            searchCatalogRevision: owner.catalogRevision - 1, candidates: hits)
        #expect(Projection.project(captured: owner, current: owner, scored: staleRevision,
            reviewedNotes: []) == nil)
        #expect(Projection.project(captured: owner, current: owner, scored: batch(owner, hits),
            reviewedNotes: [], exclusions: .init(owner: stale, editions: [])) == nil)
        #expect(try optionalOwner(db, mode: .normal) == nil)
        #expect(try optionalOwner(db, catalogRevision: -1) == nil)
        #expect(try optionalOwner(db, taskScope: .unknown) == nil)
        #expect(try optionalOwner(db, taskScope: .other) == nil)
        #expect(try optionalOwner(db, entered: false) == nil)
        #expect(try optionalOwner(db, exactPrompt: prompt + " changed") == nil)
        let tooMany = (0...Projection.maximumCandidates).map {
            candidate(hit(id: Int64($0 + 100), guide: "cap-\($0)"), position: $0)
        }
        #expect(Projection.project(captured: owner, current: owner, scored: batch(owner, tooMany), reviewedNotes: []) == nil)
        let empty = try #require(Projection.project(captured: owner, current: owner,
            scored: batch(owner, []), reviewedNotes: []))
        #expect(empty.recommendations.isEmpty && empty.projectedReferenceBytes == 0)
    }

    @Test("Actual SQLite search and separately stored current note receipt project inert bytes without enabling raw guidance or stale notes")
    func actualStoredRead() throws {
        let db = DatabaseManager.createInMemory()
        let sql = try #require(db.db), generation = try #require(db.startupReadReceipt)
        let raw = Data("Synthetic imported Markdown body, not the approved note.".utf8)
        let digest = VersionedSkillCatalogIdentity.digest(raw)
        let target = VersionedSkillReferenceTarget(editionID: 100, guideID: "fixture-actual", versionLabel: "1.0",
            sourceOrigin: "github:synthetic/fixture", sourceLocator: "Resources/fixture.md",
            sourceRevision: "fixture-revision", bodySHA256: digest)
        try sql.run("INSERT INTO versioned_skill_guide(guide_id,created_at) VALUES (?,?)",
                    target.guideID, time.timeIntervalSince1970)
        try sql.run("INSERT INTO versioned_skill_body(body_sha256,markdown_utf8,byte_count) VALUES (?,?,?)",
                    [digest, Blob(bytes: Array(raw)), Int64(raw.count)])
        try sql.run("""
            INSERT INTO versioned_skill_edition(edition_id,guide_id,version_label,source_origin,source_locator,source_revision,
              license_id,license_notice,author_declared,name,summary,category,tags,stack,declared_requirements,body_sha256,imported_at)
            VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            """, [Int64(100), target.guideID, target.versionLabel, target.sourceOrigin, target.sourceLocator,
                   target.sourceRevision, "TEST", "Synthetic test permission", "Synthetic editor", "Wrapping fixture",
                   "Imported summary is not an editorial note", "fixture", "[]", nil, nil, digest, time.timeIntervalSince1970])
        try sql.run("INSERT INTO versioned_skill_head(guide_id,edition_id) VALUES (?,?)", target.guideID, Int64(100))
        let initial = try #require(try sql.scalar("SELECT revision FROM versioned_skill_catalog_revision WHERE id=1") as? Int64)
        let content = "The visible label and its measured wrapping are separate observed facts."
        let draft = VersionedSkillReferenceNoteInput(target: target, editorialID: UUID(),
            editorialSource: "myCoder synthetic editorial fixture", reviewerDeclared: "Synthetic reviewer",
            reviewedAt: time, text: content, noteSHA256: Projection.digest(content), head: .ifAbsent)
        let imported = try db.importReviewedOwnSkillReferenceNotes([draft], expectedGeneration: generation,
                                                                   expectedCatalogRevision: initial)
        let noteID = try #require(imported.notes.first?.noteID)
        let query = try #require(VersionedSkillSearchQuery(text: "wrapping"))
        try sql.execute("PRAGMA query_only=ON")
        let page = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        #expect(page.hits.map(\.editionID) == [100])
        let noteRead = try #require(try db.readCurrentReviewedSkillReferenceNote(target: target,
            expectedGeneration: page.generation, expectedCatalogRevision: page.catalogRevision))
        let owner = try makeOwner(db, catalogRevision: page.catalogRevision)
        let candidates = page.hits.enumerated().map { candidate($0.element, position: $0.offset) }
        let scored = Projection.ScoredBatch(owner: owner, searchGeneration: page.generation,
                                            searchCatalogRevision: page.catalogRevision, candidates: candidates)
        let writes = sql.totalChanges
        let result = try #require(Projection.project(captured: owner, current: owner, scored: scored, reviewedNotes: [noteRead]))
        #expect(result.recommendations.first?.disposition == .locallySelected)
        #expect(result.recommendations.first?.referenceNote?.text == content)
        #expect(result.recommendations.first?.referenceNote?.noteSHA256 == draft.noteSHA256)
        #expect(result.projectedReferenceBytes == content.utf8.count && sql.totalChanges == writes)
        try sql.execute("PRAGMA query_only=OFF")
        let newRevision = try db.setReviewedSkillReferenceHead(target: target, expectedCurrentNoteID: noteID,
            selectedNoteID: nil, expectedGeneration: generation, expectedCatalogRevision: page.catalogRevision)
        let current = try makeOwner(db, catalogRevision: newRevision)
        try sql.execute("PRAGMA query_only=ON")
        let newPage = try #require(try db.searchVersionedSkills(query, expectedGeneration: generation))
        let newBatch = Projection.ScoredBatch(owner: current, searchGeneration: newPage.generation,
            searchCatalogRevision: newPage.catalogRevision,
            candidates: newPage.hits.enumerated().map { candidate($0.element, position: $0.offset) })
        #expect(newPage.catalogRevision == newRevision)
        #expect(try db.readCurrentReviewedSkillReferenceNote(target: target, expectedGeneration: generation,
                                                              expectedCatalogRevision: newRevision) == nil)
        // Even a retained valid old result cannot be selected under a newer revision.
        let noOldNote = try #require(Projection.project(captured: current, current: current,
            scored: newBatch, reviewedNotes: [noteRead]))
        #expect(noOldNote.recommendations.first?.disposition == .metadataOnly)
        #expect(noOldNote.projectedReferenceBytes == 0)
        #expect(Projection.project(captured: current, current: current, scored: scored,
                                    reviewedNotes: [noteRead]) == nil)
    }

    private func batch(_ owner: Projection.Owner, _ candidates: [Projection.Candidate]) -> Projection.ScoredBatch {
        .init(owner: owner, searchGeneration: owner.generation, searchCatalogRevision: owner.catalogRevision,
              candidates: candidates)
    }

    private func hit(id: Int64, guide: String, version: String = "1.0", isCurrent: Bool = true,
                     license: String? = "MIT", includeDigest: Bool = true, includeRank: Bool = true,
                     sourceLocator: String = "https://example.invalid/reference",
                     sourceOrigin: String = "fixture", sourceRevision: String = "fixture-revision") -> VersionedSkillSearchHit {
        // Synthetic Storage metadata only; the summary is never passed as a
        // separately approved reference. No source/body is fetched.
        .init(editionID: id, guideID: guide, versionLabel: version, sourceOrigin: sourceOrigin,
              sourceLocator: sourceLocator, sourceRevision: sourceRevision, licenseID: license,
              authorDeclared: "Synthetic editor", name: "Synthetic reference",
              summary: "Imported unreviewed command-like description.", category: "fixture",
              tags: ["test"], stack: ["swift"], declaredRequirements: ["fixture"],
              bodySHA256: includeDigest ? Projection.digest("Synthetic edition \(id) \(version)") : nil,
              importedAt: time, isCurrent: isCurrent, rank: includeRank ? -1.0 : nil)
    }

    private func candidate(_ hit: VersionedSkillSearchHit, position: Int,
                           compatibility: Projection.Compatibility = .matched) -> Projection.Candidate {
        .init(hit: hit, position: position, compatibility: compatibility, reason: .taskAndStack)
    }

    /// Deliberate synthetic receipt fixture available only through @testable Storage.
    /// Production consumers cannot construct this result. Actual read path is
    /// exercised separately by the integrated query/selected-note test below.
    private func note(_ owner: Projection.Owner, for hit: VersionedSkillSearchHit,
                      text: String = "The labels should remain readable.",
                      digestOverride: String? = nil, revisionOverride: Int64? = nil,
                      generationOverride: DatabaseStartupReadReceipt? = nil) throws -> VersionedSkillReferenceNoteRead {
        let digest = try #require(hit.bodySHA256)
        let target = VersionedSkillReferenceTarget(editionID: hit.editionID, guideID: hit.guideID,
            versionLabel: hit.versionLabel, sourceOrigin: hit.sourceOrigin, sourceLocator: hit.sourceLocator,
            sourceRevision: hit.sourceRevision, bodySHA256: digest)
        return .init(target: target, noteID: hit.editionID, editorialID: UUID(),
            editorialSource: "myCoder synthetic editorial fixture", reviewerDeclared: "Synthetic reviewer",
            reviewedAt: time, text: text, noteSHA256: digestOverride ?? Projection.digest(text),
            generation: generationOverride ?? owner.generation, catalogRevision: revisionOverride ?? owner.catalogRevision)
    }

    private func makeOwner(_ db: DatabaseManager, mode: ContextMode = .pointContext,
                           selectionVisit: UUID? = nil, catalogRevision: Int64? = nil,
                           catalogPresentationRevision: UUID? = nil) throws -> Projection.Owner {
        try #require(try optionalOwner(db, mode: mode, selectionVisit: selectionVisit, catalogRevision: catalogRevision,
                                       catalogPresentationRevision: catalogPresentationRevision))
    }

    private func optionalOwner(_ db: DatabaseManager, mode: ContextMode = .pointContext,
                               taskScope: Projection.TaskScope = .reviewedBenignDevelopment, entered: Bool = true,
                               exactPrompt: String? = nil, selectionVisit: UUID? = nil,
                               catalogRevision: Int64? = nil, catalogPresentationRevision: UUID? = nil) throws -> Projection.Owner? {
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: "fixture-chat",
            projectRoot: "/synthetic-reference", workspaceRoot: "/synthetic-reference"))
        let snapshot = PointRequestSnapshot(requestID: "fixture-request", userID: "fixture-user",
            assistantID: "fixture-answer", mode: mode, recordedAt: time, sessionID: scope.sessionID,
            projectRoot: scope.projectRoot, prompt: prompt, materials: [], sources: [], omitted: 0)
        return .init(snapshot: snapshot, scope: scope, userID: snapshot.userID, prompt: exactPrompt ?? prompt,
            observation: .init(mode: mode, enteredPointCollection: entered, observedAt: time),
            taskScope: taskScope, generation: generation, sceneID: scene, selectionVisit: selectionVisit ?? selection,
            feedVisit: feed, bridgeIdentity: ObjectIdentifier(db), catalogRevision: catalogRevision ?? storageRevision,
            catalogPresentationRevision: catalogPresentationRevision ?? catalog)
    }
}
