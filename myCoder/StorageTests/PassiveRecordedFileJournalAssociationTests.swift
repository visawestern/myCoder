import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage

/// Synthetic stored association evidence; no file, snapshot or undo action.
@Suite("Ambiguous passive file journal source associations")
struct PassiveRecordedFileJournalAssociationTests {
    private let root = "/synthetic-journal-association"
    private let chat = "selected-chat"
    private let foreignChat = "foreign-chat"
    private let second: Int64 = 1_704_067_200
    private let literalID = #"message:literal"\,}]"#

    private struct Source {
        let id: String
        let role: PassiveRecordedFileJournal.SourceRole
        let offset: Int64
        let utc: String
    }

    private struct Sample {
        let name: String
        let metadata: String
        let expectedID: String?
    }

    @Test("A malformed association cannot attribute either existing source; recorded file facts survive")
    func ambiguousAssociationsRemainUnknown() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let sql = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        let scope = try #require(PassiveRecordedFileJournalScope(sessionID: chat,
            projectRoot: root, workspaceRoot: root))
        let sourceRows = sources()
        let samples = try metadataSamples()
        try seed(db, sql: sql, sources: sourceRows, samples: samples)
        try sql.execute("PRAGMA query_only = ON")

        let journal = try #require(try db.readPassiveRecordedFileJournal(scope: scope, expectedGeneration: generation))
        #expect(journal.rows.count == samples.count && !journal.hasOmittedPaths && !journal.hasEarlierRecords)
        let rows = Dictionary(uniqueKeysWithValues: journal.rows.map { ($0.displayPath, $0) })
        for sample in samples {
            let row = try #require(rows[sample.name + ".swift"])
            #expect(row.operation == .write && row.storedUndoFlag == true)
            #expect(row.recordedUTC == "2024-01-01T00:01:40Z")
            if let expectedID = sample.expectedID {
                let source = try #require(sourceRows.first { $0.id.utf8.elementsEqual(expectedID.utf8) })
                #expect(row.messageID?.utf8.elementsEqual(source.id.utf8) == true)
                #expect(row.sourceRole == source.role && row.sourceMessageUTC == source.utc)
            } else {
                #expect(row.messageID == nil && row.sourceRole == nil && row.sourceMessageUTC == nil)
            }
        }
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: chat, entries: [])
        let chronology = try #require(PassiveRecordedChronology(journal: journal, routes: routes))
        #expect(chronology.dated.map(\.record) == journal.rows.reversed().map(PassiveRecordedChronology.Record.fileOperation))
        #expect(chronology.undated.isEmpty && !chronology.hasLimitedOrOmittedRecords)
        #expect(try sql.scalar("PRAGMA query_only") as? Int64 == 1)
        #expect(!String(describing: journal).contains("PRIVATE-")
                   && !String(describing: chronology).contains("PRIVATE-"))
    }

    private func sources() -> [Source] {
        [.init(id: "source-first", role: .user, offset: 1, utc: "2024-01-01T00:00:01Z"),
         .init(id: "source-second", role: .assistant, offset: 2, utc: "2024-01-01T00:00:02Z"),
         .init(id: literalID, role: .system, offset: 3, utc: "2024-01-01T00:00:03Z")]
    }

    /// Literal malformed stored objects, alongside ordinary producer JSON.
    private func metadataSamples() throws -> [Sample] {
        let literalObject: [String: Any] = [
            "messageId": literalID,
            "padding": ["markers": ["PRIVATE-METADATA: ,}", "quoted: \"", "slash: \\"]]
        ]
        let producerJSON = String(decoding: try JSONSerialization.data(withJSONObject: literalObject), as: UTF8.self)
        return [
            .init(name: "first", metadata: #"{"messageId":"source-first"}"#, expectedID: "source-first"),
            .init(name: "second", metadata: #"{"message\u0049d":"source-second","extra":{"list":[{"value":"colon: ,}"}]}}"#,
                  expectedID: "source-second"),
            .init(name: "literal", metadata: producerJSON, expectedID: literalID),
            .init(name: "distinct-extra-keys", metadata: #"{"messageId":"source-first","e\u0301":1,"\u00e9":2}"#,
                  expectedID: "source-first"),
            .init(name: "foreign", metadata: #"{"messageId":"source-foreign"}"#, expectedID: nil),
            .init(name: "duplicate", metadata: #"{"messageId":"source-first","messageId":"source-second"}"#, expectedID: nil),
            .init(name: "escaped-duplicate", metadata: #"{"messageId":"source-first","message\u0049d":"source-second"}"#,
                  expectedID: nil),
            .init(name: "same-value-duplicate", metadata: #"{"messageId":"source-first","messageId":"source-first"}"#,
                  expectedID: nil),
            .init(name: "other-duplicate", metadata: #"{"messageId":"source-first","extra":1,"extra":2}"#, expectedID: nil),
            .init(name: "nested-duplicate", metadata: #"{"messageId":"source-second","extra":[{"a":1,"a":2}]}"#, expectedID: nil),
            .init(name: "trailing-comma", metadata: #"{"messageId":"source-first",}"#, expectedID: nil),
            .init(name: "nested-trailing-comma", metadata: #"{"messageId":"source-first","extra":[1,]}"#, expectedID: nil),
            .init(name: "nested-only", metadata: #"{"other":{"messageId":"source-second"}}"#, expectedID: nil)
        ]
    }

    /// Writes only test fixture rows before enabling SQLite query_only.
    private func seed(_ db: DatabaseManager, sql: Connection, sources: [Source], samples: [Sample]) throws {
        try db.insertProject(id: root, name: "Synthetic", path: root)
        try db.insertSession(id: chat, projectId: root, title: "Selected", directory: root)
        try db.insertSession(id: foreignChat, projectId: root, title: "Foreign", directory: root)
        for source in sources {
            try db.insertMessage(id: source.id, sessionId: chat, role: source.role.rawValue, content: "PRIVATE-SOURCE")
            try sql.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                        [second + source.offset, source.id])
        }
        try db.insertMessage(id: "source-foreign", sessionId: foreignChat, role: "assistant", content: "PRIVATE-FOREIGN")
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try sql.execute("""
            CREATE TABLE "\(table)" (
              id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
              target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL,
              can_undo INTEGER NOT NULL
            )
            """)
        for sample in samples {
            let values: [Binding?] = [UUID().uuidString, chat, "write_file", root + "/" + sample.name + ".swift",
                                      "PRIVATE-SNAPSHOT", sample.metadata, second + 100, Int64(1)]
            try sql.run("INSERT INTO \"\(table)\" VALUES (?,?,?,?,?,?,?,?)", values)
        }
    }
}
