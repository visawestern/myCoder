import Foundation
import SQLite
import SQLite3
import Testing
@testable import MyCoderStorage

@Suite("Versioned local task relevance; lexical suggestions only", .serialized)
struct VersionedSkillTaskRelevanceTests {
    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let generation: DatabaseStartupReadReceipt
        let guideCount: Int
    }

    @Test("Bounded English and Russian words, fixed Russian stems and binary filters")
    func boundedTokens() throws {
        let query = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "Помоги исправить отмену асинхронной операции Swift actor Sendable",
            stack: "swift", limit: 999))
        #expect(query.terms.map(\.token) == ["отмен", "асинхрон", "операции", "actor", "sendable"])
        #expect(query.terms.map(\.matchesPrefix) == [true, true, false, false, false])
        #expect(query.matchExpression == "{name summary tags} : (\"отмен\"* OR \"асинхрон\"* OR \"операции\" OR \"actor\" OR \"sendable\")")
        #expect(query.limit == 8 && !query.omittedAdditionalTerms)
        let lexical = try #require(VersionedSkillTaskRelevanceQuery(taskText: "Rust OR * borrow AND borrow", stack: "rust"))
        #expect(lexical.matchExpression == "{name summary tags} : (\"borrow\")")
        #expect(VersionedSkillTaskRelevanceQuery(taskText: "safe\0bad") == nil)
        #expect(VersionedSkillTaskRelevanceQuery(taskText: "Bearer synthetic-fixture-not-a-real-secret") == nil)
        #expect(VersionedSkillTaskRelevanceQuery(taskText: String(repeating: "x", count: 65)) == nil)
        #expect(VersionedSkillTaskRelevanceQuery(taskText: String(repeating: "word ", count: 410)) == nil)
        #expect(VersionedSkillTaskRelevanceQuery(taskText: "state", stack: " swift ") == nil)
        let capped = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "alpha beta gamma delta epsilon zeta theta iota kappa"))
        #expect(capped.terms.count == 8 && capped.omittedAdditionalTerms)
        let equivalent = try #require(VersionedSkillTaskRelevanceQuery(taskText: "state", stack: "é"))
        let different = try #require(VersionedSkillTaskRelevanceQuery(taskText: "state", stack: "e\u{301}"))
        #expect(equivalent != different)
        let generic = try #require(VersionedSkillTaskRelevanceQuery(taskText: "Помоги мне просто сделать это"))
        #expect(generic.terms.isEmpty && generic.matchExpression == nil)
    }

    @Test("Real approved corpus yields relevant current editions without reading bodies")
    func actualCorpusAndRanking() throws {
        let f = try readOnlyFixture()
        let swift = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "Помоги исправить отмену асинхронной операции Swift actor Sendable",
            stack: "swift", limit: 4))
        let rust = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "Как правильно передать владение Rust ownership move clone", stack: "rust", limit: 4))
        let flutter = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "Подскажи как разобрать локальный JSON в Flutter: сериализация fromJson toJson",
            stack: "flutter", limit: 4))
        let expected = [
            "reference-awesome-copilot-swift-concurrency", "reviewed-rust-book-owned-value-transfer",
            "reference-flutter-agent-plugins-flutter-implement-json-serialization"
        ]
        let queries = [swift, rust, flutter]
        try withoutBodiesOrHistory(f.sql) {
            for (query, expectedGuide) in zip(queries, expected) {
                let page = try #require(try f.db.searchVersionedSkillsForTask(query, expectedGeneration: f.generation))
                #expect(page.hits.count <= 4)
                let topThree = Array(page.hits.prefix(3).map(\.guideID))
                #expect(topThree.contains(expectedGuide), "Relevant guide not in top 3: \(topThree)")
                let match = try #require(page.matches.first(where: { $0.edition.guideID == expectedGuide }))
                let hit = match.edition
                #expect(match.hasMultipleTopics)
                #expect(match.matchedTopics.count >= 2)
                if let firstWeak = page.matches.firstIndex(where: { !$0.hasMultipleTopics }) {
                    #expect(page.matches[firstWeak...].allSatisfy { !$0.hasMultipleTopics })
                }
                #expect(hit.isCurrent && hit.bodySHA256 != nil && hit.rank?.isFinite == true)
                #expect(hit.stack?.contains(query.stack ?? "") == true)
                let exact = try #require(try f.db.readVersionedSkillEdition(guideID: hit.guideID,
                    versionLabel: hit.versionLabel, expectedGeneration: f.generation))
                #expect(exact.edition.editionID == hit.editionID && exact.edition.bodySHA256 == hit.bodySHA256)
                #expect(exact.catalogRevision == page.catalogRevision && page.generation == f.generation)
                let repeated = try #require(try f.db.searchVersionedSkillsForTask(query, expectedGeneration: f.generation))
                #expect(repeated == page)
                print("Task relevance (real \(f.guideCount)): ranked evidence=\(page.matches.map { match in (match.edition.guideID, match.matchedTopics.map(\.token)) })")
            }
        }
        #expect(try f.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    @Test("Unknown, generic and mismatching exact scope stay empty; manual AND remains literal")
    func emptyAndScope() throws {
        let f = try readOnlyFixture()
        let none = [
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Помоги мне просто сделать это")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Swift", stack: "swift")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Как испечь шоколадный торт со сливочным кремом")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "actor cancellation", stack: "Swift")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "actor cancellation", stack: "unknown-stack")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "actor cancellation", stack: "swift", tag: "Actor-isolation"))
        ]
        let exact = try #require(VersionedSkillTaskRelevanceQuery(taskText: "actor cancellation zzunmatched",
            stack: "swift", tag: "actor-isolation"))
        let literal = try #require(VersionedSkillSearchQuery(text: "actor cancellation zzunmatched", tag: "actor-isolation",
            stack: "swift"))
        let oneTopic = try #require(VersionedSkillTaskRelevanceQuery(taskText: "Sendable", stack: "swift"))
        let withWeak = try #require(VersionedSkillTaskRelevanceQuery(
            taskText: "Помоги исправить отмену асинхронной операции Swift actor Sendable", stack: "swift"))
        try withoutBodiesOrHistory(f.sql) {
            for query in none {
                let page = try #require(try f.db.searchVersionedSkillsForTask(query, expectedGeneration: f.generation))
                #expect(page.hits.isEmpty && !page.hasMore)
            }
            let relevant = try #require(try f.db.searchVersionedSkillsForTask(exact, expectedGeneration: f.generation))
            #expect(relevant.hits.map(\.guideID) == ["reference-awesome-copilot-swift-concurrency"])
            #expect(relevant.matches.first?.hasMultipleTopics == true)
            let single = try #require(try f.db.searchVersionedSkillsForTask(oneTopic, expectedGeneration: f.generation))
            let singleMatch = try #require(single.matches.first)
            #expect(singleMatch.edition.guideID == "reference-awesome-copilot-swift-concurrency")
            #expect(singleMatch.matchedTopics.map(\.token) == ["sendable"] && !singleMatch.hasMultipleTopics)
            let mixed = try #require(try f.db.searchVersionedSkillsForTask(withWeak, expectedGeneration: f.generation))
            let strong = try #require(mixed.matches.first)
            #expect(strong.edition.guideID == "reference-awesome-copilot-swift-concurrency" && strong.hasMultipleTopics)
            #expect(strong.matchedTopics.map(\.token) == ["отмен", "асинхрон", "операции", "actor", "sendable"])
            if let weakIndex = mixed.matches.firstIndex(where: { $0.edition.guideID == "manual-storage-reference-retention-plan-pure" }) {
                #expect(weakIndex > 0)
                #expect(!mixed.matches[weakIndex].hasMultipleTopics)
            }
            // Preserve the actual weak-evidence oracle even as relevant new
            // guides legitimately compete for a bounded shortlist position.
            let weakOnly = try #require(VersionedSkillTaskRelevanceQuery(
                taskText: "Помоги исправить отмену асинхронной операции Swift actor Sendable",
                stack: "swift", tag: "retention"))
            let weakPage = try #require(try f.db.searchVersionedSkillsForTask(weakOnly, expectedGeneration: f.generation))
            let weak = try #require(weakPage.matches.first(where: { $0.edition.guideID == "manual-storage-reference-retention-plan-pure" }))
            #expect(weak.matchedTopics.map(\.token) == ["операции"] && !weak.hasMultipleTopics)
            #expect(try f.db.searchVersionedSkills(literal, expectedGeneration: f.generation)?.hits == [])
        }
        let other = DatabaseManager.createInMemory()
        let otherGeneration = try #require(other.startupReadReceipt)
        #expect(try f.db.searchVersionedSkillsForTask(exact, expectedGeneration: otherGeneration) == nil)
    }

    @Test("Actual approved metadata corpus query plan uses FTS and reports observed p95")
    func realCorpusPerformance() throws {
        let f = try readOnlyFixture()
        let queries = [
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Swift actor cancellation", stack: "swift")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Rust ownership move clone", stack: "rust")),
            try #require(VersionedSkillTaskRelevanceQuery(taskText: "Flutter JSON serialization", stack: "flutter"))
        ]
        try withoutBodiesOrHistory(f.sql) {
            for query in queries {
                let statement = try #require(DatabaseManager.versionedSkillTaskRelevanceStatement(query: query))
                let plan = try SQLiteSafeQuery.rows(f.sql.prepare("EXPLAIN QUERY PLAN " + statement.sql, statement.bindings))
                let details = plan.compactMap { row in row.count > 3 ? row[3] as? String : nil }.joined(separator: " ")
                #expect(details.contains("VIRTUAL TABLE INDEX"))
                let first = try #require(try f.db.searchVersionedSkillsForTask(query, expectedGeneration: f.generation))
                #expect(!first.hits.isEmpty)
            }
            var timings: [Double] = []
            for _ in 0..<30 {
                for query in queries {
                    let start = DispatchTime.now().uptimeNanoseconds
                    let page = try #require(try f.db.searchVersionedSkillsForTask(query, expectedGeneration: f.generation))
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    #expect(!page.hits.isEmpty)
                    timings.append(Double(elapsed) / 1_000_000)
                }
            }
            timings.sort()
            let p95Index = Int(ceil(Double(timings.count) * 0.95)) - 1
            let p95 = timings[p95Index]
            #expect(timings.count == 90 && p95.isFinite)
            print("Task relevance real \(f.guideCount) guide corpus: n=\(timings.count) p95=\(String(format: "%.3f", p95))ms; in-memory local metadata, not model or end-to-end task latency")
        }
    }

    /// - Input: no real user database; exact current compiled approved bundle inventory.
    /// - Output: isolated query-only catalog with all current approved heads and exact counts.
    /// - What: import actual independently reviewed sources only into :memory:.
    /// - Dependencies: approved pack loader, importer and SQLite read receipt.
    private func readOnlyFixture() throws -> Fixture {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let inventory = try VersionedReviewedReferencePack.preflightInventory()
        try #require(inventory.logicalGuideCount >= 139 && inventory.editionCount >= 140)
        let manual = try VersionedManualSkillSeed.bundledEditions()
        _ = try db.importReviewedSkillEditions(manual, expectedGeneration: generation)
        for pack in inventory.descriptors {
            let proposals = try VersionedReviewedReferencePack.bundledEditions(packID: pack.id)
            _ = try db.importReviewedSkillEditions(proposals, expectedGeneration: generation)
        }
        try #require(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_guide") as? Int64
            == Int64(inventory.logicalGuideCount))
        try #require(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_edition") as? Int64
            == Int64(inventory.editionCount))
        try #require(try sql.scalar("SELECT COUNT(*) FROM versioned_skill_head") as? Int64
            == Int64(inventory.logicalGuideCount))
        try sql.execute("PRAGMA query_only = ON")
        return .init(db: db, sql: sql, generation: generation, guideCount: inventory.logicalGuideCount)
    }

    /// - Input: local in-memory catalog and one scoped read closure.
    /// - Output: result only if forbidden payload/unrelated reads never occur.
    /// - What: SQLite authorizer denies body, license notice, chat/verification
    ///   reads; query_only independently rejects writes.
    /// - Dependencies: SQLite3 authorizer and current isolated connection.
    private func withoutBodiesOrHistory<T>(_ sql: Connection, _ read: () throws -> T) throws -> T {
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
}
