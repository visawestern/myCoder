import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage

@Suite("Versioned local skill metadata search and selected edition read", .serialized)
struct VersionedSkillSearchTests {
    private let time = 1_700_000_000.0
    private let markdown = "# Synthetic reference\nLocal metadata fixture."
    private let notice = "Synthetic test only."

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let generation: DatabaseStartupReadReceipt
        let digest: String
    }

    @Test("Literal bounded tokens and exact filters do not become FTS commands")
    func literalQuery() throws {
        let query = try #require(VersionedSkillSearchQuery(text: "Swift swift \" OR * café",
            tag: "architecture", stack: "SwiftUI", versionLabel: "1.0", limit: 200))
        #expect(query.terms == ["swift", "or", "café"])
        #expect(query.matchExpression == "\"swift\" AND \"or\" AND \"café\"")
        let prefix = try #require(VersionedSkillSearchQuery(text: "swift \"OR\" caf*", matchLastPrefix: true))
        #expect(prefix.matchExpression == "\"swift\" AND \"or\" AND \"caf\"*")
        #expect(prefix != VersionedSkillSearchQuery(text: "swift or caf"))
        #expect(VersionedSkillSearchQuery(text: "Go", matchLastPrefix: true)?.matchExpression == "\"go\"")
        #expect(query.limit == VersionedSkillCatalogLimits.maxSearchResults)
        #expect(VersionedSkillSearchQuery(text: " * \" ") == nil)
        #expect(VersionedSkillSearchQuery(text: "safe\0bad") == nil)
        #expect(VersionedSkillSearchQuery(text: String(repeating: "x", count: 65)) == nil)
        #expect(VersionedSkillSearchQuery(text: (0..<9).map { "term\($0)" }.joined(separator: " ")) == nil)
        let a = try #require(VersionedSkillSearchQuery(text: "", tag: "é"))
        let b = try #require(VersionedSkillSearchQuery(text: "", tag: "e\u{301}"))
        #expect(a != b)
        #expect(VersionedSkillSearchQuery(text: " \t\n").map(\.terms) == [])
    }

    @Test("Filter latest recorded observation by exact edition before applying the page limit")
    func latestObservation() throws {
        let f = try fixture()
        for id in 1...4 {
            try insertEdition(f, id: Int64(id), guide: "test-\(id)", name: "Swift", summary: "Guide",
                              stack: ["Swift"], tags: [])
        }
        for (id, result) in [(1, "passed"), (1, "failed"), (2, "inconclusive"), (4, "passed")] {
            try insertVerification(f, editionID: Int64(id), outcome: result, kind: "check-" + result)
        }
        let expected: [VersionedSkillSearchQuery.Evidence: String] = [
            .passed: "test-4", .failed: "test-1", .inconclusive: "test-2", .missing: "test-3"
        ]
        for (status, guide) in expected {
            let query = try #require(VersionedSkillSearchQuery(text: "Swift", stack: "Swift", evidence: status, limit: 1))
            let page = try #require(try f.db.searchVersionedSkills(query, expectedGeneration: f.generation))
            #expect(page.hits.map(\.guideID) == [guide])
            #expect(!page.hasMore)
        }
    }

    @Test("BM25 weights descriptive metadata; exact filters precede the bounded page")
    func rankingAndExactFilters() throws {
        let f = try fixture()
        try insertEdition(f, id: 1, guide: "guide-a", name: "Swift", summary: "other",
                          stack: ["SwiftUI"], tags: ["architecture"])
        try insertEdition(f, id: 2, guide: "guide-b", name: "other", summary: "Swift",
                          stack: ["swiftui"], tags: ["architecture"])
        try insertEdition(f, id: 3, guide: "guide-c", name: "Swift", summary: "other",
                          stack: ["Rust"], tags: ["Architecture"])
        try insertEdition(f, id: 4, guide: "guide-reference", name: "Swift", summary: "other",
                          stack: nil, tags: [], referenceOnly: true)
        try f.sql.execute("PRAGMA query_only = ON")
        let query = try #require(VersionedSkillSearchQuery(text: "swift", tag: "architecture"))
        let page = try withoutBodyPayload(f.sql) {
            try #require(try f.db.searchVersionedSkills(query, expectedGeneration: f.generation))
        }
        #expect(page.hits.map(\.guideID) == ["guide-a", "guide-b"])
        let firstRank = try #require(page.hits.first?.rank)
        let lastRank = try #require(page.hits.last?.rank)
        #expect(firstRank < lastRank && !page.hasMore && page.nextCursor == nil)
        let small = try #require(VersionedSkillSearchQuery(text: "swift", tag: "architecture", limit: 1))
        let rankFirst = try #require(try f.db.searchVersionedSkills(small, expectedGeneration: f.generation))
        let rankCursor = try #require(rankFirst.nextCursor)
        let rankSecond = try #require(try f.db.searchVersionedSkills(small, cursor: rankCursor, expectedGeneration: f.generation))
        #expect(rankFirst.hits.map(\.guideID) == ["guide-a"])
        #expect(rankSecond.hits.map(\.guideID) == ["guide-b"] && !rankSecond.hasMore)
        let exact = try #require(VersionedSkillSearchQuery(text: "swift", stack: "swiftui", versionLabel: "1.0", limit: 1))
        let exactPage = try #require(try f.db.searchVersionedSkills(exact, expectedGeneration: f.generation))
        #expect(exactPage.hits.map(\.guideID) == ["guide-b"])
        #expect(exactPage.hits.first?.stack == ["swiftui"])
        let referenceQuery = try #require(VersionedSkillSearchQuery(text: "swift", includeReferenceOnly: true))
        let refs = try #require(try f.db.searchVersionedSkills(referenceQuery, expectedGeneration: f.generation))
        let ref = try #require(refs.hits.first { $0.guideID == "guide-reference" })
        #expect(ref.bodySHA256 == nil && ref.stack == nil && ref.declaredRequirements == nil)
        let injected = try #require(VersionedSkillSearchQuery(text: "swift OR *"))
        #expect(try f.db.searchVersionedSkills(injected, expectedGeneration: f.generation)?.hits == [])
        #expect(try f.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Current head pages and historical editions pin the catalog revision and byte owner")
    func currentAndHistory() throws {
        let f = try fixture()
        let guide = "guide-é"
        try insertEdition(f, id: 1, guide: guide, version: "1.0", name: "Swift old", summary: "architecture",
                          stack: ["Swift"], tags: ["design"])
        try insertEdition(f, id: 2, guide: guide, version: "2.0", name: "Swift new", summary: "architecture",
                          stack: ["Swift"], tags: ["design"], newGuide: false, setHead: false)
        try insertEdition(f, id: 3, guide: "guide-other", name: "Swift", summary: "architecture",
                          stack: [], tags: ["design"])
        try f.sql.run("UPDATE versioned_skill_head SET edition_id=? WHERE guide_id=?", Int64(2), guide)
        let ranked = try #require(VersionedSkillSearchQuery(text: "swift", versionLabel: "1.0", limit: 1))
        let oldHeadSearch = try #require(try f.db.searchVersionedSkills(ranked, expectedGeneration: f.generation))
        #expect(oldHeadSearch.hits.map(\.guideID) == ["guide-other"])
        let browse = try #require(VersionedSkillSearchQuery(text: "", limit: 1))
        let first = try #require(try f.db.searchVersionedSkills(browse, expectedGeneration: f.generation))
        let cursor = try #require(first.nextCursor)
        #expect(first.hits.map(\.editionID) == [3] && first.hasMore)
        let second = try #require(try f.db.searchVersionedSkills(browse, cursor: cursor, expectedGeneration: f.generation))
        #expect(second.hits.map(\.editionID) == [2] && !second.hasMore)
        #expect(first.catalogRevision == second.catalogRevision)
        let changed = try #require(VersionedSkillSearchQuery(text: "", tag: "design", limit: 1))
        #expect(try f.db.searchVersionedSkills(changed, cursor: cursor, expectedGeneration: f.generation) == nil)

        let history = try #require(try withoutBodyPayload(f.sql) {
            try f.db.listVersionedSkillEditions(guideID: guide, limit: 1, expectedGeneration: f.generation)
        })
        let historyCursor = try #require(history.nextCursor)
        #expect(history.editions.map(\.editionID) == [2] && history.editions.first?.isCurrent == true)
        let old = try #require(try f.db.listVersionedSkillEditions(guideID: guide, cursor: historyCursor,
                                                                limit: 1, expectedGeneration: f.generation))
        #expect(old.editions.map(\.editionID) == [1] && old.editions.first?.isCurrent == false)
        let exactOld = try withoutBodyPayload(f.sql) {
            try #require(try f.db.readVersionedSkillEdition(guideID: guide, versionLabel: "1.0",
                                                            expectedGeneration: f.generation))
        }
        #expect(exactOld.edition.editionID == 1 && exactOld.edition.isCurrent == false)
        #expect(exactOld.catalogRevision == history.catalogRevision)
        #expect(try f.db.readVersionedSkillEdition(guideID: guide, versionLabel: "1.00",
                                                    expectedGeneration: f.generation) == nil)
        #expect(try f.db.readVersionedSkillEdition(guideID: "guide-e\u{301}", versionLabel: "1.0",
                                                    expectedGeneration: f.generation) == nil)
        #expect(try f.db.listVersionedSkillEditions(guideID: "guide-e\u{301}", cursor: historyCursor,
                                                  limit: 1, expectedGeneration: f.generation) == nil)
        try f.sql.run("UPDATE versioned_skill_head SET edition_id=? WHERE guide_id=?", Int64(1), guide)
        #expect(try f.db.searchVersionedSkills(browse, cursor: cursor, expectedGeneration: f.generation) == nil)
        #expect(try f.db.listVersionedSkillEditions(guideID: guide, cursor: historyCursor,
                                                  limit: 1, expectedGeneration: f.generation) == nil)
        let refreshed = try #require(try f.db.searchVersionedSkills(browse, expectedGeneration: f.generation))
        #expect(refreshed.catalogRevision > first.catalogRevision)
        let other = DatabaseManager.createInMemory()
        let otherGeneration = try #require(other.startupReadReceipt)
        #expect(try f.db.searchVersionedSkills(browse, expectedGeneration: otherGeneration) == nil)
    }

    @Test("Only an explicitly selected exact edition opens its verified bytes and its own saved checks")
    func exactSelectedBody() throws {
        let f = try fixture()
        let guide = "guide-é"
        try insertEdition(f, id: 1, guide: guide, name: "Swift one", summary: "guide",
                          stack: ["Swift"], tags: [])
        try insertEdition(f, id: 2, guide: guide, version: "2.0", name: "Swift two", summary: "guide",
                          stack: nil, tags: [], newGuide: false, setHead: false)
        try f.sql.run("UPDATE versioned_skill_head SET edition_id=? WHERE guide_id=?", Int64(2), guide)
        try insertVerification(f, editionID: 1, outcome: "passed", kind: "synthetic-manual")
        try insertVerification(f, editionID: 2, outcome: "inconclusive", kind: "different-edition")
        let different = VersionedSkillCatalogIdentity.digest(Data("not this body".utf8))
        try f.sql.run("INSERT INTO versioned_skill_body(body_sha256,markdown_utf8,byte_count) VALUES (?,?,?)",
                      different, Blob(bytes: Array(markdown.utf8)), Int64(markdown.utf8.count))
        try insertEdition(f, id: 3, guide: "damaged-body", name: "Synthetic", summary: "hash mismatch",
                          stack: [], tags: [], digestOverride: different)
        try f.sql.execute("PRAGMA query_only = ON")
        let selected = try #require(try f.db.readVersionedSkillEditionBody(guideID: guide, editionID: 1,
            expectedDigest: f.digest, expectedGeneration: f.generation))
        #expect(selected.markdown.utf8.elementsEqual(markdown.utf8))
        #expect(selected.bodySHA256 == f.digest && selected.edition.isCurrent == false)
        #expect(selected.licenseNotice == notice)
        #expect(selected.verifications.map(\.checkKind) == ["synthetic-manual"])
        #expect(selected.verifications.map(\.outcome) == ["passed"])
        #expect(!selected.hasMoreVerifications && !selected.hasInvalidVerificationRecords)
        #expect(try f.db.readVersionedSkillEditionBody(guideID: "guide-e\u{301}", editionID: 1,
            expectedDigest: f.digest, expectedGeneration: f.generation) == nil)
        #expect(try f.db.readVersionedSkillEditionBody(guideID: guide, editionID: 1,
            expectedDigest: different, expectedGeneration: f.generation) == nil)
        #expect(try f.db.readVersionedSkillEditionBody(guideID: "damaged-body", editionID: 3,
            expectedDigest: different, expectedGeneration: f.generation) == nil)
        #expect(try f.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Malformed raw provenance and placeholder body licenses cannot be returned as approved references")
    func damagedProvenanceAndLicense() throws {
        let f = try fixture()
        try insertEdition(f, id: 1, guide: "local-selector", name: "Selector", summary: "Local symbolic record",
            stack: [], tags: [], sourceLocatorOverride: "fixture/guide.json#record[id=one]")
        try insertEdition(f, id: 2, guide: "bad-origin", name: "BadOrigin", summary: "Synthetic invalid source",
            stack: [], tags: [], sourceOriginOverride: "https://fixture.invalid/?query=synthetic")
        try insertEdition(f, id: 3, guide: "bad-locator", name: "BadLocator", summary: "Synthetic invalid source",
            stack: [], tags: [], sourceLocatorOverride: "https://fixture-user:fixture-pass@fixture.invalid/item")
        try insertEdition(f, id: 4, guide: "moving-revision", name: "MovingRevision", summary: "No immutable revision",
            stack: [], tags: [], sourceRevisionOverride: "latest")
        try insertEdition(f, id: 5, guide: "placeholder-license", name: "PlaceholderLicense", summary: "Not a real license",
            stack: [], tags: [], licenseIDOverride: "unlicensed")
        try insertEdition(f, id: 6, guide: "placeholder-notice", name: "PlaceholderNotice", summary: "Not a real notice",
            stack: [], tags: [], licenseNoticeOverride: "unknown")
        try f.sql.execute("PRAGMA query_only = ON")
        let selector = try withoutBodyPayload(f.sql) {
            try #require(try f.db.readVersionedSkillEdition(guideID: "local-selector", versionLabel: "1.0",
                                                            expectedGeneration: f.generation))
        }
        #expect(selector.edition.sourceLocator == "fixture/guide.json#record[id=one]")
        for (id, guide, name) in [(Int64(2), "bad-origin", "BadOrigin"), (3, "bad-locator", "BadLocator"),
                                  (4, "moving-revision", "MovingRevision"), (5, "placeholder-license", "PlaceholderLicense")] {
            let query = try #require(VersionedSkillSearchQuery(text: name))
            let result = try f.db.searchVersionedSkills(query, expectedGeneration: f.generation)
            #expect(result == nil)
            #expect(try f.db.readVersionedSkillEdition(guideID: guide, versionLabel: "1.0",
                                                        expectedGeneration: f.generation) == nil)
            #expect(try f.db.readVersionedSkillEditionBody(guideID: guide, editionID: id,
                expectedDigest: f.digest, expectedGeneration: f.generation) == nil)
        }
        // A metadata read must not open the notice just to detect damage.
        let noticeMetadata = try withoutBodyPayload(f.sql) {
            try #require(try f.db.readVersionedSkillEdition(guideID: "placeholder-notice", versionLabel: "1.0",
                                                            expectedGeneration: f.generation))
        }
        #expect(noticeMetadata.edition.bodySHA256 == f.digest)
        #expect(try f.db.readVersionedSkillEditionBody(guideID: "placeholder-notice", editionID: 6,
            expectedDigest: f.digest, expectedGeneration: f.generation) == nil)
    }

    @Test("SYNTHETIC 20,000 current editions: actual indexed top-K without reading bodies")
    func syntheticTwentyThousand() throws {
        let f = try fixture()
        let inserted = 20_000
        try insertSyntheticHeads(f, count: inserted)
        #expect(try f.sql.scalar("SELECT count(*) FROM versioned_skill_edition") as? Int64 == Int64(inserted))
        #expect(try f.sql.scalar("SELECT count(*) FROM versioned_skill_search") as? Int64 == Int64(inserted))
        let query = try #require(VersionedSkillSearchQuery(text: "benchmarkneedle", stack: "swift", limit: 8))
        let plan = try #require(DatabaseManager.versionedSkillSearchStatement(query: query, cursor: nil))
        let steps = try SQLiteSafeQuery.rows(f.sql.prepare("EXPLAIN QUERY PLAN " + plan.sql, plan.bindings))
        let descriptions = steps.compactMap { $0.last as? String }
        #expect(descriptions.contains { $0.contains("VIRTUAL TABLE INDEX") })
        try f.sql.execute("PRAGMA query_only = ON")
        var elapsed: [Double] = []
        let expectedIDs: [Int64] = (0..<8).map { index in Int64(index) * 422 + 1 }
        try withoutBodyPayload(f.sql) {
            let warmed = try #require(try f.db.searchVersionedSkills(query, expectedGeneration: f.generation))
            #expect(warmed.hits.count == 8)
            for _ in 0..<12 {
                let start = ProcessInfo.processInfo.systemUptime
                let page = try #require(try f.db.searchVersionedSkills(query, expectedGeneration: f.generation))
                elapsed.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
                #expect(page.hits.count == 8 && page.hasMore)
                let actualIDs: [Int64] = page.hits.map(\.editionID)
                #expect(actualIDs == expectedIDs)
                #expect(page.hits.allSatisfy { $0.isCurrent && $0.stack == ["swift"] && $0.rank != nil })
            }
        }
        let sorted = elapsed.sorted()
        let p50 = sorted[sorted.count / 2], p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let rareSteps = try profileSearchVM(f, query: query)
        let common = try #require(VersionedSkillSearchQuery(text: "synthetic architecture", limit: 8))
        let commonPlan = try #require(DatabaseManager.versionedSkillSearchStatement(query: common, cursor: nil))
        let commonSteps = try SQLiteSafeQuery.rows(f.sql.prepare("EXPLAIN QUERY PLAN " + commonPlan.sql,
                                                                commonPlan.bindings))
        #expect(commonSteps.contains { ($0.last as? String)?.contains("VIRTUAL TABLE INDEX") == true })
        var broadSamples: [Double] = []
        try withoutBodyPayload(f.sql) {
            let warm = try #require(try f.db.searchVersionedSkills(common, expectedGeneration: f.generation))
            #expect(warm.hits.count == 8 && warm.hasMore)
            for _ in 0..<5 {
                let start = ProcessInfo.processInfo.systemUptime
                let page = try #require(try f.db.searchVersionedSkills(common, expectedGeneration: f.generation))
                broadSamples.append((ProcessInfo.processInfo.systemUptime - start) * 1_000)
                #expect(page.hits.map(\.editionID) == warm.hits.map(\.editionID))
            }
        }
        let commonVM = try profileSearchVM(f, query: common)
        let broad = broadSamples.sorted()
        print("SYNTHETIC ONLY: \(inserted) indexed editions; rare top8 warm ms p50=\(p50), p95=\(p95), VM=\(rareSteps); common p50=\(broad[broad.count / 2]), p95=\(broad.last ?? 0), VM=\(commonVM)")
        #expect(try f.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private final class ProfileCapture {
        var steps = 0
        var matching = 0
    }

    /// - Input: dedicated synthetic DB and actual production query.
    /// - Output: executed VM instructions of the FTS statement only.
    /// - What: measure rare vs common matches without a fixed performance promise.
    /// - Dependencies: SQLite PROFILE callback on this isolated connection.
    private func profileSearchVM(_ f: Fixture, query: VersionedSkillSearchQuery) throws -> Int {
        let capture = ProfileCapture()
        let context = Unmanaged.passUnretained(capture).toOpaque()
        let status = sqlite3_trace_v2(f.sql.handle, UInt32(SQLITE_TRACE_PROFILE), { _, context, statement, _ in
            guard let context, let statement else { return 0 }
            let handle = OpaquePointer(statement)
            guard let sql = sqlite3_sql(handle), String(cString: sql).contains("versioned_skill_search MATCH ?")
            else { return 0 }
            let capture = Unmanaged<ProfileCapture>.fromOpaque(context).takeUnretainedValue()
            capture.matching += 1
            capture.steps += Int(sqlite3_stmt_status(handle, SQLITE_STMTSTATUS_VM_STEP, 0))
            return 0
        }, context)
        defer { withExtendedLifetime(capture) { _ = sqlite3_trace_v2(f.sql.handle, 0, nil, nil) } }
        try #require(status == SQLITE_OK)
        _ = try #require(try f.db.searchVersionedSkills(query, expectedGeneration: f.generation))
        #expect(capture.matching == 1 && capture.steps > 0)
        return capture.steps
    }

    /// SQLite itself denies guide payloads or unrelated user tables during a list/search.
    private func withoutBodyPayload<T>(_ sql: Connection, _ read: () throws -> T) throws -> T {
        let status = sqlite3_set_authorizer(sql.handle, { _, operation, rawTable, rawColumn, _, _ in
            guard operation == SQLITE_READ, let rawTable else { return SQLITE_OK }
            let table = String(cString: rawTable)
            if table == "versioned_skill_body", let rawColumn, String(cString: rawColumn) == "markdown_utf8" {
                return SQLITE_DENY
            }
            if table == "versioned_skill_edition", let rawColumn, String(cString: rawColumn) == "license_notice" {
                return SQLITE_DENY
            }
            if ["messages", "message_parts", "sessions", "projects", "versioned_skill_verification"].contains(table) {
                return SQLITE_DENY
            }
            return SQLITE_OK
        }, nil)
        try #require(status == SQLITE_OK)
        defer { _ = sqlite3_set_authorizer(sql.handle, nil, nil) }
        return try read()
    }

    private func fixture() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db), generation = try #require(db.startupReadReceipt)
        let bytes = Data(markdown.utf8), digest = VersionedSkillCatalogIdentity.digest(bytes)
        try sql.run("INSERT INTO versioned_skill_body(body_sha256,markdown_utf8,byte_count) VALUES(?,?,?)",
                    digest, Blob(bytes: Array(bytes)), Int64(bytes.count))
        return .init(db: db, sql: sql, generation: generation, digest: digest)
    }

    private let editionSQL = """
        INSERT INTO versioned_skill_edition(edition_id,guide_id,version_label,source_origin,source_locator,source_revision,
          license_id,license_notice,author_declared,name,summary,category,tags,stack,declared_requirements,body_sha256,imported_at)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        """

    private func insertEdition(_ f: Fixture, id: Int64, guide: String, version: String = "1.0",
        name: String, summary: String, stack: [String]?, tags: [String], referenceOnly: Bool = false,
        newGuide: Bool = true, setHead: Bool = true, digestOverride: String? = nil,
        sourceOriginOverride: String? = nil, sourceLocatorOverride: String? = nil, sourceRevisionOverride: String? = nil,
        licenseIDOverride: String? = nil, licenseNoticeOverride: String? = nil) throws {
        if newGuide { try f.sql.run("INSERT INTO versioned_skill_guide(guide_id,created_at) VALUES(?,?)", guide, time) }
        let statement = try f.sql.prepare(editionSQL)
        try statement.run(try editionBindings(f, id: id, guide: guide, version: version,
            name: name, summary: summary, stack: stack, tags: tags,
            referenceOnly: referenceOnly, digestOverride: digestOverride, sourceOriginOverride: sourceOriginOverride,
            sourceLocatorOverride: sourceLocatorOverride, sourceRevisionOverride: sourceRevisionOverride,
            licenseIDOverride: licenseIDOverride, licenseNoticeOverride: licenseNoticeOverride))
        if setHead {
            try f.sql.run("INSERT INTO versioned_skill_head(guide_id,edition_id) VALUES(?,?)", guide, id)
        }
    }

    private func editionBindings(_ f: Fixture, id: Int64, guide: String, version: String, name: String,
        summary: String, stack: [String]?, tags: [String], referenceOnly: Bool, digestOverride: String?,
        sourceOriginOverride: String? = nil, sourceLocatorOverride: String? = nil, sourceRevisionOverride: String? = nil,
        licenseIDOverride: String? = nil, licenseNoticeOverride: String? = nil) throws -> [Binding?] {
        typealias Identity = VersionedSkillCatalogIdentity
        typealias Limits = VersionedSkillCatalogLimits
        let tags = try #require(Identity.encodedMetadata(tags, maxBytes: Limits.tagStackBytes))
        let stack = try stack.map { try #require(Identity.encodedMetadata($0, maxBytes: Limits.tagStackBytes)) }
        return [id, guide, version, sourceOriginOverride ?? "local:synthetic-catalog",
                sourceLocatorOverride ?? "fixture/\(guide)/\(version)", sourceRevisionOverride ?? "fixture-r1",
                referenceOnly ? nil : (licenseIDOverride ?? "CC0-1.0"),
                referenceOnly ? nil : (licenseNoticeOverride ?? notice), "Synthetic author",
                name, summary, "architecture", tags, stack, nil, referenceOnly ? nil : (digestOverride ?? f.digest), time]
    }

    private func insertVerification(_ f: Fixture, editionID: Int64, outcome: String, kind: String) throws {
        try f.sql.run("""
            INSERT INTO versioned_skill_verification(edition_id,body_sha256,check_kind,environment,outcome,observed_at,detail)
            VALUES(?,?,?,?,?,?,?)
            """, editionID, f.digest, kind, "Synthetic local fixture", outcome, time, "Not a live provider check")
    }

    /// Prepared statements avoid synthetic fixture setup overhead being mistaken for search cost.
    private func insertSyntheticHeads(_ f: Fixture, count: Int) throws {
        let guideInsert = try f.sql.prepare("INSERT INTO versioned_skill_guide(guide_id,created_at) VALUES(?,?)")
        let editionInsert = try f.sql.prepare(editionSQL)
        let headInsert = try f.sql.prepare("INSERT INTO versioned_skill_head(guide_id,edition_id) VALUES(?,?)")
        typealias Identity = VersionedSkillCatalogIdentity
        typealias Limits = VersionedSkillCatalogLimits
        let tags = try #require(Identity.encodedMetadata(["design"], maxBytes: Limits.tagStackBytes))
        let swift = try #require(Identity.encodedMetadata(["swift"], maxBytes: Limits.tagStackBytes))
        let rust = try #require(Identity.encodedMetadata(["rust"], maxBytes: Limits.tagStackBytes))
        try f.sql.transaction {
            for index in 0..<count {
                let guide = String(format: "synthetic-%05d", index)
                let id = Int64(index + 1)
                try guideInsert.run(guide, time)
                try editionInsert.run([id, guide, "1.0", "local:synthetic-catalog", "fixture/\(guide)", "fixture-r1",
                    "CC0-1.0", notice, "Synthetic author", index % 211 == 0 ? "benchmarkneedle guide" : "ordinary fixture",
                    "synthetic architecture", "architecture", tags, index % 422 == 0 ? swift : rust, nil, f.digest, time])
                try headInsert.run(guide, id)
            }
        }
    }
}
