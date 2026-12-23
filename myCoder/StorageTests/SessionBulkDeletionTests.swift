import SQLite
import Testing
@testable import MyCoderStorage

@Suite("Bulk chat exclusions and rollback")
struct SessionBulkDeletionTests {
    enum Scope: CaseIterable, Sendable { case shared, project }
    enum Rule: CaseIterable, Sendable {
        case archived, old

        var makeIneligible: String {
            switch self {
            case .archived: "is_archived = 0"
            case .old: "updated_at = 4102444800"
            }
        }
    }

    @Test(arguments: Scope.allCases, Rule.allCases)
    func aLaterCandidateThatChangesIsKeptWithItsChildren(scope: Scope, rule: Rule) throws {
        let fixture = try makeFixture(scope: scope)
        try fixture.db.execute("""
            CREATE TRIGGER fixture_refresh_candidate AFTER DELETE ON \(fixture.sessions)
            WHEN old.id = 'a'
            BEGIN
                UPDATE \(fixture.sessions) SET \(rule.makeIneligible) WHERE id = 'b';
            END
            """)
        #expect(try fixture.remove(rule) == 1)
        try fixture.expectRows(["b", "keep"])
    }

    @Test(arguments: Scope.allCases, Rule.allCases)
    func aLateErrorRollsBackEarlierChatAndChildren(scope: Scope, rule: Rule) throws {
        let fixture = try makeFixture(scope: scope)
        try fixture.db.execute("""
            CREATE TRIGGER fixture_abort_later_chat BEFORE DELETE ON \(fixture.sessions)
            WHEN old.id = 'b'
            BEGIN
                SELECT RAISE(ABORT, 'fixture: abort after the first chat');
            END
            """)
        do {
            _ = try fixture.remove(rule)
            Issue.record("Expected SQLite to abort after the first deletion")
        } catch {
            // The entire entry point must throw, not return a partial count.
        }
        try fixture.expectRows(["a", "b", "keep"])
    }

    @Test(arguments: Scope.allCases, Rule.allCases)
    func aPredicateLostDuringCascadeRollsBackInsteadOfDeletingOnlyChildren(scope: Scope, rule: Rule) throws {
        let fixture = try makeFixture(scope: scope)
        try fixture.db.execute("""
            CREATE TRIGGER fixture_refresh_parent AFTER DELETE ON \(fixture.parts)
            WHEN old.id = 'part-b'
            BEGIN
                UPDATE \(fixture.sessions) SET \(rule.makeIneligible) WHERE id = 'b';
            END
            """)
        #expect(throws: SessionBulkDeletion.Failure.self) { _ = try fixture.remove(rule) }
        try fixture.expectRows(["a", "b", "keep"])
    }

    private struct Fixture {
        let db: Connection
        let sessions: String
        let messages: String
        let parts: String
        let remove: (Rule) throws -> Int

        func expectRows(_ ids: [String]) throws {
            for (table, prefix) in [(sessions, ""), (messages, "msg-"), (parts, "part-")] {
                let rows = try SQLiteSafeQuery.rows(db.prepare("SELECT id FROM \(table) ORDER BY id"))
                #expect(rows.compactMap { $0[0] as? String } == ids.map { prefix + $0 })
            }
        }
    }

    private func makeFixture(scope: Scope) throws -> Fixture {
        let ids = ["a", "b", "keep"]
        let fixture: Fixture
        switch scope {
        case .shared:
            let db = DatabaseManager(inMemory: true)
            let connection = try #require(db.db)
            try db.insertProject(id: "p", name: "Fixture", path: "/synthetic-delete")
            for id in ids {
                try db.insertSession(id: id, projectId: "p", title: id, directory: "/synthetic-delete")
                try db.insertMessage(id: "msg-\(id)", sessionId: id, role: "user", content: "fixture")
                try db.insertMessagePart(id: "part-\(id)", messageId: "msg-\(id)", type: "text",
                                         content: "fixture", sequenceOrder: 0)
            }
            fixture = Fixture(db: connection, sessions: "sessions", messages: "messages", parts: "message_parts") { rule in
                switch rule {
                case .archived: try db.deleteArchivedSessions()
                case .old: try db.deleteSessionsOlderThan(days: 30)
                }
            }
        case .project:
            let db = try ProjectDatabaseManager.createInMemory(projectPath: "/synthetic-delete")
            for id in ids {
                try db.insertSession(id: id, title: id, directory: "/synthetic-delete")
                try db.insertMessage(id: "msg-\(id)", sessionId: id, role: "user", content: "fixture")
                try db.insertMessagePart(id: "part-\(id)", messageId: "msg-\(id)", type: "text",
                                         content: "fixture", sequenceOrder: 0)
            }
            fixture = Fixture(db: db.db, sessions: db.tableName(base: "sessions"),
                              messages: db.tableName(base: "messages"), parts: db.tableName(base: "message_parts")) { rule in
                switch rule {
                case .archived: try db.deleteArchivedSessions()
                case .old: try db.deleteSessionsOlderThan(days: 30)
                }
            }
        }
        try fixture.db.execute("""
            UPDATE \(fixture.sessions) SET is_archived = 1, updated_at = 1 WHERE id IN ('a', 'b');
            UPDATE \(fixture.sessions) SET is_archived = 0, updated_at = 4102444800 WHERE id = 'keep';
            """)
        return fixture
    }
}
