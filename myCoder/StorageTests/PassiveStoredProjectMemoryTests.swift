import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage

@Suite("Selected-chat stored project memory provenance")
struct PassiveStoredProjectMemoryTests {
    private let rootA = "/synthetic-memory-project-A"
    private let rootB = "/synthetic-memory-project-B"
    private let chatA = "synthetic-chat-A"
    private let chatB = "synthetic-chat-B"
    private let chatOther = "synthetic-chat-other-project"
    private let time: Int64 = 1_704_067_200

    @Test("Actual persisted memory uses only exact same-chat source metadata, not other facts or message text")
    func sameChatStoredSources() throws {
        let fixture = try makeFixture()
        let db = fixture.db
        let sourceA = "source-é"
        let sourceB = "source-e\u{301}"
        #expect(sourceA == sourceB && !sourceA.utf8.elementsEqual(sourceB.utf8))
        try db.insertMessage(id: sourceA, sessionId: chatA, role: "user", content: "PRIVATE-SOURCE-BODY")
        try db.insertMessage(id: sourceB, sessionId: chatB, role: "assistant", content: "PRIVATE-FOREIGN-BODY")
        try db.insertMessage(id: "source-assistant", sessionId: chatA, role: "assistant", content: "PRIVATE-ANSWER")
        try db.insertMessage(id: "source-other", sessionId: chatOther, role: "user", content: "PRIVATE-OTHER")
        try fixture.connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                                   [time, sourceA] as [Binding?])
        try fixture.connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                                   [time + 10, "source-assistant"] as [Binding?])
        let storeA = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        let storeB = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootB))
        try storeA.upsert(chunk("one", project: rootA, kind: "decision", text: "Recorded claim",
                               source: sourceA, created: time + 20, updated: time + 30))
        try storeA.upsert(chunk("two", project: rootA, kind: "fact", text: "Synthetic answer Bearer sk-fictional-memory-value1234",
                               source: "source-assistant", created: time + 21, updated: time + 31))
        try storeA.upsert(chunk("foreign-chat", project: rootA, kind: "fact", text: "PRIVATE-OTHER-CHAT",
                               source: sourceB, created: time, updated: time + 40))
        try storeA.upsert(chunk("unassociated", project: rootA, kind: "fact", text: "PRIVATE-UNASSOCIATED",
                               source: nil, created: time, updated: time + 41))
        try storeA.upsert(chunk("foreign-project", project: rootB, kind: "fact", text: "PRIVATE-WRONG-PROJECT",
                               source: sourceA, created: time, updated: time + 42))
        try storeB.upsert(chunk("other-project", project: rootB, kind: "fact", text: "Other project memory",
                               source: "source-other", created: time, updated: time + 43))
        let selected = try #require(scope(chatA, rootA))
        let read = try db.readPassiveStoredProjectMemory(scope: selected, expectedGeneration: fixture.generation)
        let memory = try #require(read)
        try #require(memory.rows.count == 2)
        #expect(memory.rows.map(\.sourceRole) == [.assistant, .user])
        #expect(memory.rows.map(\.recordedKind) == [.fact, .decision])
        #expect(memory.rows.map(\.sourceMessageID) == ["source-assistant", sourceA])
        #expect(memory.rows[1].sourceMessageUTC == "2024-01-01T00:00:00Z")
        #expect(memory.rows[1].recordedCreatedUTC == "2024-01-01T00:00:20Z")
        #expect(memory.rows[1].recordedUpdatedUTC == "2024-01-01T00:00:30Z")
        #expect(memory.rows[1].preview == "Recorded claim")
        let preview = try #require(memory.rows[0].preview)
        #expect(preview.contains("[masked]") && !preview.contains("sk-fictional-memory-value1234"))
        #expect(!String(describing: memory).contains("PRIVATE-"))
        let selectedB = try #require(scope(chatB, rootA))
        let readB = try db.readPassiveStoredProjectMemory(scope: selectedB, expectedGeneration: fixture.generation)
        #expect(readB?.rows.map(\.preview) == ["PRIVATE-OTHER-CHAT"])
        let reopenedA = try db.readPassiveStoredProjectMemory(scope: selected, expectedGeneration: fixture.generation)
        #expect(reopenedA == memory)
    }

    @Test("Malformed TEXT and oversized previews remain unknown; exact byte boundary is bounded")
    func strictBoundedPreview() throws {
        let fixture = try makeFixture()
        try fixture.db.insertMessage(id: "source", sessionId: chatA, role: "user", content: "PRIVATE")
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "memory_chunks")
        let prefix = Array("é ".utf8)
        let bytes4096 = prefix + Array(repeating: UInt8(0x20), count: 4_096 - prefix.count)
        let bytes4097 = bytes4096 + [0x20]
        let invalid = Array("invalid-".utf8) + [0xff]
        let nul = Array("valid-prefix".utf8) + [0] + Array("suffix".utf8)
        try raw(fixture.connection, table: table, id: "nul", bytes: nul, kind: "fact", updated: time)
        try raw(fixture.connection, table: table, id: "invalid", bytes: invalid, kind: "fact", updated: time + 1)
        try raw(fixture.connection, table: table, id: "exact", bytes: bytes4096, kind: "unknown-kind", updated: time + 2)
        try raw(fixture.connection, table: table, id: "overlong", bytes: bytes4097, kind: "decision", updated: time + 3)
        let a = try #require(scope(chatA, rootA))
        let read = try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation)
        let memory = try #require(read)
        try #require(memory.rows.count == 4)
        #expect(memory.rows[0].preview == nil)
        #expect(memory.rows[1].previewTruncated && memory.rows[1].recordedKind == nil)
        let truncated = try #require(memory.rows[1].preview)
        #expect(truncated.hasPrefix("é ") && truncated.count == 513 && truncated.hasSuffix("…"))
        #expect(memory.rows[2].preview == nil && memory.rows[3].preview == nil)
        #expect(memory.rows.allSatisfy { $0.sourceRole == .user })
    }

    @Test("Control scalars are unavailable while ordinary multiline memory remains readable")
    func previewControls() throws {
        let fixture = try makeFixture()
        try fixture.db.insertMessage(id: "source", sessionId: chatA, role: "user", content: "PRIVATE")
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "memory_chunks")
        let escaped = Array("before".utf8) + [0x1B] + Array("[2Jafter".utf8)
        let allowed = "one\r\ntwo\tthree"
        try raw(fixture.connection, table: table, id: "escaped", bytes: escaped, kind: "fact", updated: time)
        try raw(fixture.connection, table: table, id: "multiline", bytes: Array(allowed.utf8),
                kind: "fact", updated: time + 1)
        let selected = try #require(scope(chatA, rootA))
        let read = try fixture.db.readPassiveStoredProjectMemory(scope: selected, expectedGeneration: fixture.generation)
        let memory = try #require(read)
        try #require(memory.rows.count == 2)
        #expect(memory.rows[0].preview == allowed)
        #expect(memory.rows[1].preview == nil && !memory.rows[1].previewTruncated)
    }

    @Test("Canonically equivalent project and session spellings do not alias stored records")
    func exactScopeSpellings() throws {
        let fixture = try makeFixture()
        let db = fixture.db
        let rootNFC = "/synthetic-project-é"
        let rootNFD = "/synthetic-project-e\u{301}"
        let chatNFC = "synthetic-chat-é"
        let chatNFD = "synthetic-chat-e\u{301}"
        #expect(rootNFC == rootNFD && !rootNFC.utf8.elementsEqual(rootNFD.utf8))
        #expect(chatNFC == chatNFD && !chatNFC.utf8.elementsEqual(chatNFD.utf8))
        try db.insertProject(id: rootNFC, name: "Synthetic NFC", path: rootNFC)
        try db.insertProject(id: rootNFD, name: "Synthetic NFD", path: rootNFD)
        try db.insertSession(id: chatNFC, projectId: rootNFC, title: "NFC", directory: rootNFC)
        try db.insertSession(id: chatNFD, projectId: rootNFC, title: "NFD", directory: rootNFC)
        try db.insertMessage(id: "nfc-message", sessionId: chatNFC, role: "user", content: "PRIVATE")
        try db.insertMessage(id: "nfd-message", sessionId: chatNFD, role: "user", content: "PRIVATE")
        let prefix = ProjectTableNamespace.tablePrefix(projectID: rootNFC)
        try ProjectMemoryStore.createSchema(fixture.connection, prefix: prefix)
        try ProjectMemoryStore.createSchema(fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootNFD))
        let store = ProjectMemoryStore(db: fixture.connection, prefix: prefix)
        try store.upsert(chunk("nfc", project: rootNFC, kind: "fact", text: "Exact NFC chat",
                               source: "nfc-message", created: time, updated: time))
        try store.upsert(chunk("nfd", project: rootNFC, kind: "fact", text: "Exact NFD chat",
                               source: "nfd-message", created: time, updated: time + 1))
        try store.upsert(chunk("foreign-project", project: rootNFD, kind: "fact", text: "PRIVATE-ALIAS-PROJECT",
                               source: "nfc-message", created: time, updated: time + 2))
        let selected = try #require(scope(chatNFC, rootNFC))
        let aliasChat = try #require(scope(chatNFD, rootNFC))
        let aliasRoot = try #require(scope(chatNFC, rootNFD))
        let read = try db.readPassiveStoredProjectMemory(scope: selected, expectedGeneration: fixture.generation)
        #expect(read?.rows.map(\.preview) == ["Exact NFC chat"])
        let aliasRead = try db.readPassiveStoredProjectMemory(scope: aliasChat, expectedGeneration: fixture.generation)
        #expect(aliasRead?.rows.map(\.preview) == ["Exact NFD chat"])
        #expect(try db.readPassiveStoredProjectMemory(scope: aliasRoot, expectedGeneration: fixture.generation) == nil)
    }

    @Test("Missing table and wrong prepared generation cannot become an empty selected memory")
    func missingOrStale() throws {
        let db = DatabaseManager.createInMemory()
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try db.insertProject(id: rootA, name: "Synthetic A", path: rootA)
        try db.insertSession(id: chatA, projectId: rootA, title: "Synthetic", directory: rootA)
        let a = try #require(scope(chatA, rootA))
        #expect(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: generation) == nil)
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "memory_chunks")
        let existing = try SQLiteSafeQuery.rows(connection.prepare(
            "SELECT name FROM sqlite_master WHERE name = ?", [table]))
        #expect(existing.isEmpty)
        try ProjectMemoryStore.createSchema(connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        let emptyRead = try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: generation)
        let empty = try #require(emptyRead)
        #expect(empty.rows.isEmpty && !empty.hasEarlierRecords)
        let wrong = try #require(scope(chatA, rootB))
        #expect(try db.readPassiveStoredProjectMemory(scope: wrong, expectedGeneration: generation) == nil)
        let another = DatabaseManager.createInMemory()
        let otherGeneration = try #require(another.startupReadReceipt)
        #expect(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: otherGeneration) == nil)
        db.db = db.db
        #expect(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: generation) == nil)
    }

    @Test("Latest matching memory is capped at 50 without reading stored file or tag payloads")
    func boundedRows() throws {
        let fixture = try makeFixture()
        try fixture.db.insertMessage(id: "source", sessionId: chatA, role: "user", content: "PRIVATE")
        let store = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        for i in 0..<55 {
            try store.upsert(chunk("record-\(i)", project: rootA, kind: "task", text: "record \(i)", source: "source",
                                   created: time, updated: time + Int64(i)))
        }
        let a = try #require(scope(chatA, rootA))
        let read = try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation)
        let memory = try #require(read)
        #expect(memory.rows.count == 50 && memory.hasEarlierRecords)
        #expect(memory.rows.first?.preview == "record 54" && memory.rows.last?.preview == "record 5")
        #expect(!String(describing: memory).contains("PRIVATE-"))
    }

    @Test("Literal SQLite search finds an older stored fact beyond the latest 50, with exact source ownership")
    func literalSearchAcrossOwnedMemory() throws {
        let fixture = try makeFixture()
        let db = fixture.db
        let sourceA = "source-é"
        let sourceB = "source-e\u{301}"
        try db.insertMessage(id: sourceA, sessionId: chatA, role: "user", content: "PRIVATE-SOURCE-BODY")
        try db.insertMessage(id: sourceB, sessionId: chatB, role: "assistant", content: "PRIVATE-OTHER-CHAT")
        try db.insertMessage(id: "alias-in-a", sessionId: chatA, role: "assistant", content: "PRIVATE-ALIAS")
        try db.insertMessage(id: "other-source", sessionId: chatOther, role: "user", content: "PRIVATE-OTHER-PROJECT")
        let storeA = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        let storeB = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootB))
        let literal = "needle %_ ' exact é"
        let alias = literal.decomposedStringWithCanonicalMapping
        let long = String(repeating: "prefix ", count: 90) + literal + " stored outcome"
        try storeA.upsert(chunk("older", project: rootA, kind: "decision", text: long, source: sourceA,
                               created: time, updated: time))
        for i in 1...60 {
            try storeA.upsert(chunk("new-\(i)", project: rootA, kind: "task", text: "unrelated \(i)",
                                   source: sourceA, created: time, updated: time + Int64(i)))
        }
        try storeA.upsert(chunk("alias", project: rootA, kind: "fact", text: alias, source: "alias-in-a",
                               created: time, updated: time + 61))
        try storeA.upsert(chunk("foreign-chat", project: rootA, kind: "fact", text: literal, source: sourceB,
                               created: time, updated: time + 62))
        try storeA.upsert(chunk("foreign-project", project: rootB, kind: "fact", text: literal, source: sourceA,
                               created: time, updated: time + 63))
        try storeA.upsert(chunk("unlinked", project: rootA, kind: "fact", text: literal, source: nil,
                               created: time, updated: time + 64))
        try storeB.upsert(chunk("other", project: rootB, kind: "fact", text: literal, source: "other-source",
                               created: time, updated: time + 65))
        let a = try #require(scope(chatA, rootA))
        let b = try #require(scope(chatB, rootA))
        let query = try #require(PassiveStoredMemorySearchQuery(literal: literal))
        let aliasQuery = try #require(PassiveStoredMemorySearchQuery(literal: alias))
        #expect(query != aliasQuery)
        let latest = try #require(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation))
        #expect(latest.rows.count == 50 && !latest.rows.contains { $0.recordedKind == .decision })
        let found = try #require(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                                      search: query))
        try #require(found.rows.count == 1)
        let row = try #require(found.rows.first)
        let display = try #require(row.preview)
        #expect(display.range(of: literal, options: .literal) != nil && display.count <= 512 && display.hasPrefix("…"))
        #expect(row.previewTruncated && row.recordedKind == .decision && row.sourceRole == .user)
        #expect(row.sourceMessageID.utf8.elementsEqual(sourceA.utf8) && found.search == query)
        #expect(row.recordedCreatedUTC == "2024-01-01T00:00:00Z" && !found.hasEarlierRecords)
        #expect(!String(describing: found.rows).contains("PRIVATE-"))
        let foundAlias = try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                               search: aliasQuery)
        #expect(foundAlias?.rows.map(\.sourceMessageID) == ["alias-in-a"])
        let foundB = try db.readPassiveStoredProjectMemory(scope: b, expectedGeneration: fixture.generation, search: query)
        #expect(foundB?.rows.count == 1 && foundB?.rows.first?.sourceMessageID.utf8.elementsEqual(sourceB.utf8) == true)
        let returnedA = try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                              search: query)
        #expect(returnedA == found)
        let wrong = try #require(scope(chatA, rootB))
        #expect(try db.readPassiveStoredProjectMemory(scope: wrong, expectedGeneration: fixture.generation, search: query) == nil)
        let caseMismatch = try #require(PassiveStoredMemorySearchQuery(literal: literal.uppercased()))
        let empty = try #require(try db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                                      search: caseMismatch))
        #expect(empty.rows.isEmpty && empty.search == caseMismatch)
    }

    @Test("Search result cap and strict displayed matches never expose removed or invalid text")
    func boundedLiteralCandidates() throws {
        let fixture = try makeFixture()
        try fixture.db.insertMessage(id: "source", sessionId: chatA, role: "user", content: "PRIVATE")
        let store = ProjectMemoryStore(db: fixture.connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        for i in 0..<55 {
            try store.upsert(chunk("match-\(i)", project: rootA, kind: "task", text: "literal-group \(i)",
                                   source: "source", created: time, updated: time + Int64(i)))
        }
        let a = try #require(scope(chatA, rootA))
        let group = try #require(PassiveStoredMemorySearchQuery(literal: "literal-group"))
        let found = try #require(try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                                              search: group))
        #expect(found.rows.count == 50 && found.hasEarlierRecords)
        #expect(found.rows.first?.preview == "literal-group 54" && found.rows.last?.preview == "literal-group 5")
        let token = "sk-fictional-memory-value1234"
        try store.upsert(chunk("redacted", project: rootA, kind: "fact", text: "Bearer " + token,
                               source: "source", created: time, updated: time + 70))
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "memory_chunks")
        try raw(fixture.connection, table: table, id: "invalid-search", bytes: Array("hidden-literal ".utf8) + [0xff],
                kind: "fact", updated: time + 71)
        try raw(fixture.connection, table: table, id: "overlong-search",
                bytes: Array("hidden-literal ".utf8) + Array(repeating: UInt8(0x20), count: 4096),
                kind: "fact", updated: time + 72)
        let secret = try #require(PassiveStoredMemorySearchQuery(literal: token))
        let hidden = try #require(PassiveStoredMemorySearchQuery(literal: "hidden-literal"))
        let removed = try #require(try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                                                search: secret))
        let invalid = try #require(try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: fixture.generation,
                                                                                search: hidden))
        #expect(removed.rows.isEmpty && invalid.rows.isEmpty)
        #expect(!removed.hasOmittedInvalidSources && !invalid.hasOmittedInvalidSources)
        let another = DatabaseManager.createInMemory()
        let stale = try #require(another.startupReadReceipt)
        #expect(try fixture.db.readPassiveStoredProjectMemory(scope: a, expectedGeneration: stale, search: group) == nil)
    }

    @Test("Exact literal input is printable, nonblank and bounded by UTF-8 bytes")
    func queryValidation() {
        #expect(PassiveStoredMemorySearchQuery(literal: "") == nil)
        #expect(PassiveStoredMemorySearchQuery(literal: "  ") == nil)
        #expect(PassiveStoredMemorySearchQuery(literal: "bad\nvalue") == nil)
        #expect(PassiveStoredMemorySearchQuery(literal: String(repeating: "é", count: 128)) != nil)
        #expect(PassiveStoredMemorySearchQuery(literal: String(repeating: "é", count: 129)) == nil)
        #expect(PassiveStoredMemorySearchQuery(literal: " %_ ")?.literal == " %_ ")
    }

    /// - Input: fictional session and project. - Output: exact local selected scope.
    /// - What: no filesystem. - Dependencies: existing passive owner.
    private func scope(_ session: String, _ root: String) -> PassiveRecordedFileJournalScope? {
        .init(sessionID: session, projectRoot: root, workspaceRoot: root)
    }

    /// - Input: fictional existing stored memory metadata.
    /// - Output: value passed to actual ProjectMemoryStore persistence.
    /// - What: no mining/summarization or live user data.
    /// - Dependencies: ProjectMemoryChunk.
    private func chunk(_ id: String, project: String, kind: String, text: String, source: String?,
                       created: Int64, updated: Int64) -> ProjectMemoryChunk {
        .init(id: id, projectID: project, kind: kind, text: text, files: ["PRIVATE-FILE-METADATA"],
              tags: ["PRIVATE-TAG-METADATA"], sourceMessageID: source, createdAt: created, updatedAt: updated)
    }

    /// - Input: isolated fictional project/chat fixtures.
    /// - Output: actual in-memory prepared database and existing memory schemas.
    /// - What: test-only setup, no project manager/home or actual files.
    /// - Dependencies: DatabaseManager and ProjectMemoryStore.
    private func makeFixture() throws -> (db: DatabaseManager, connection: Connection, generation: DatabaseStartupReadReceipt) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try db.insertProject(id: rootA, name: "Synthetic A", path: rootA)
        try db.insertProject(id: rootB, name: "Synthetic B", path: rootB)
        try db.insertSession(id: chatA, projectId: rootA, title: "Synthetic A", directory: rootA)
        try db.insertSession(id: chatB, projectId: rootA, title: "Synthetic B", directory: rootA)
        try db.insertSession(id: chatOther, projectId: rootB, title: "Other project", directory: rootB)
        try ProjectMemoryStore.createSchema(connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootA))
        try ProjectMemoryStore.createSchema(connection, prefix: ProjectTableNamespace.tablePrefix(projectID: rootB))
        return (db, connection, generation)
    }

    /// - Input: explicitly malformed synthetic TEXT bytes and current source.
    /// - Output: actual in-memory SQLite record preserving those bytes.
    /// - What: exercises reader's strict UTF8 and byte limits without active memory code.
    /// - Dependencies: Blob bindings and test-only INSERT.
    private func raw(_ connection: Connection, table: String, id: String, bytes: [UInt8],
                     kind: String, updated: Int64) throws {
        let values: [Binding?] = [id, rootA, kind, Blob(bytes: bytes), "[]", "[]", "source", time, updated]
        try connection.run("""
            INSERT INTO "\(table)" (id,project_id,kind,text,files_json,tags_json,source_message_id,created_at,updated_at)
            VALUES (?,?,?,CAST(? AS TEXT),?,?,?,?,?)
            """, values)
    }
}
