import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage

@Suite("Prepared selected-project recorded file journal")
struct PassiveRecordedFileJournalTests {
    private let rootA = "/synthetic-recorded-journal-A"
    private let rootB = "/synthetic-recorded-journal-B"
    private let sessionA = "chat-A"
    private let sessionB = "chat-B"
    private let time: Int64 = 1_704_067_200

    @Test("Registered system alias sees its own writer namespace until the sibling root is registered")
    func registeredAlias() throws {
        let f = try makeFixture()
        let root = "/private/tmp/alias-journal"
        let writer = "/tmp/alias-journal"
        let chat = "journal-alias"
        try f.db.insertProject(id: root, name: "Registered", path: root)
        try f.db.insertSession(id: chat, projectId: root, title: "Synthetic", directory: root)
        try createJournal(f.connection, root: writer)
        try insert(f.connection, root: writer, session: chat, action: "edit_file", path: root + "/hint.swift", at: time)
        let selected = try #require(scope(chat, root))
        #expect(try f.db.readPassiveRecordedFileJournal(scope: selected, expectedGeneration: f.generation)?.rows.count == 1)
        try f.db.insertProject(id: writer, name: "Separate", path: writer)
        #expect(try f.db.readPassiveRecordedFileJournal(scope: selected, expectedGeneration: f.generation) == nil)
    }

    @Test("Only actual same-project/session recorded operations and owned message associations appear")
    func exactScopeAndMetadata() throws {
        let fixture = try makeFixture()
        let db = fixture.db
        let connection = fixture.connection
        let a = try #require(scope(sessionA, rootA))
        let nfc = "message-é"
        let nfd = "message-e\u{301}"
        try db.insertMessage(id: nfc, sessionId: sessionA, role: "assistant", content: "PRIVATE-MESSAGE-BODY")
        try db.insertMessage(id: nfd, sessionId: sessionB, role: "user", content: "PRIVATE-FOREIGN-BODY")
        try connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                           [time - 20, nfc])
        try connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                           [time - 30, nfd])
        try insert(connection, root: rootA, session: sessionA, action: "write_file", path: rootA + "/src/a.swift",
                   at: time, message: nfc)
        try insert(connection, root: rootA, session: sessionA, action: "edit_file", path: rootA + "/src/b.swift",
                   at: time + 1, message: nfd)
        try insert(connection, root: rootA, session: sessionA, action: "append_file", path: rootB + "/private.txt",
                   at: time + 2)
        try insert(connection, root: rootA, session: sessionA, action: "append_file", path: rootA + "/../outside",
                   at: time + 3)
        try insert(connection, root: rootA, session: sessionA, action: "run_command", path: rootA + "/command.txt",
                   at: time + 4)
        // Wrong owner in a valid namespace; same ID in another namespace.
        try insert(connection, root: rootA, session: sessionB, action: "write_file", path: rootA + "/foreign.txt",
                   at: time + 5)
        try insert(connection, root: rootB, session: sessionA, action: "write_file", path: rootB + "/foreign.txt",
                   at: time + 6)
        let read = try db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        #expect(journal.scope == a && journal.generation == fixture.generation)
        #expect(journal.rows.map(\.displayPath) == ["src/b.swift", "src/a.swift"])
        #expect(journal.rows.map(\.operation) == [.edit, .write])
        #expect(journal.rows.map(\.recordedUTC) == ["2024-01-01T00:00:01Z", "2024-01-01T00:00:00Z"])
        #expect(journal.rows.map(\.messageID) == [nil, nfc])
        #expect(journal.rows.map(\.sourceRole) == [nil, .assistant])
        #expect(journal.rows.map(\.sourceMessageUTC) == [nil, "2023-12-31T23:59:40Z"])
        #expect(journal.hasOmittedPaths && !journal.hasEarlierRecords)
        #expect(!String(describing: journal).contains("PRIVATE-"))
        let foreign = try #require(scope(sessionA, rootB))
        #expect(try db.readPassiveRecordedFileJournal(scope: foreign, expectedGeneration: fixture.generation) == nil)
    }

    @Test("Only stored integer undo markers are projected; no rollback or operation time is inferred")
    func literalStoredUndoFlag() throws {
        let fixture = try makeFixture()
        let selected = try #require(scope(sessionA, rootA))
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "undo_stack")
        let values: [(name: String, stored: Binding, expected: Bool?)] = [
            ("set", Int64(1), true), ("cleared", Int64(0), false),
            ("negative", Int64(-1), nil), ("other-integer", Int64(2), nil),
            ("real", Double(0.5), nil), ("text", "true", nil), ("blob", Blob(bytes: [0x31]), nil)
        ]
        for (index, value) in values.enumerated() {
            let path = rootA + "/" + value.name
            try insert(fixture.connection, root: rootA, session: sessionA, action: "edit_file",
                       path: path, at: time + Int64(index))
            try fixture.connection.run("UPDATE \"\(table)\" SET can_undo = ? WHERE target_path = ? COLLATE BINARY",
                                       [value.stored, path])
        }
        try insert(fixture.connection, root: rootA, session: sessionB, action: "edit_file",
                   path: rootA + "/foreign", at: time + 100)
        // No snapshot is resolved, and this actual reader must work while SQLite
        // explicitly forbids writes. A non-usable marker is not proof of undo success.
        try fixture.connection.execute("PRAGMA query_only = ON")
        let journal = try #require(try fixture.db.readPassiveRecordedFileJournal(
            scope: selected, expectedGeneration: fixture.generation))
        let rows = Dictionary(uniqueKeysWithValues: journal.rows.map { ($0.displayPath, $0) })
        #expect(rows.count == values.count && rows["foreign"] == nil)
        for value in values {
            let row = try #require(rows[value.name])
            #expect(row.storedUndoFlag == value.expected)
            #expect(row.messageID == nil && row.sourceRole == nil)
        }
        #expect(rows["set"]?.recordedUTC == "2024-01-01T00:00:00Z")
        #expect(rows["cleared"]?.recordedUTC == "2024-01-01T00:00:01Z")
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: sessionA, entries: [])
        let timeline = try #require(PassiveRecordedChronology(journal: journal, routes: routes))
        let ordered = values.map { value in rows[value.name] }.compactMap { $0 }
        #expect(timeline.dated.map(\.record) == ordered.map(PassiveRecordedChronology.Record.fileOperation))
        #expect(timeline.dated.map(\.utc) == ordered.map(\.recordedUTC))
        #expect(!String(describing: journal).contains("PRIVATE-SNAPSHOT"))
    }

    @Test("Existing source roles and UTC stay distinct from operation time; invalid source fields stay unknown")
    func sourceMetadataIsOnlyExistingMessageMetadata() throws {
        let fixture = try makeFixture()
        let a = try #require(scope(sessionA, rootA))
        let inputs: [(String, String)] = [
            ("user", "user"), ("assistant", "assistant"), ("system", "system"),
            ("malformed-role", "assistant"), ("invalid-time", "assistant")
        ]
        for (index, input) in inputs.enumerated() {
            try fixture.db.insertMessage(id: input.0, sessionId: sessionA, role: input.1, content: "PRIVATE-SOURCE")
            try fixture.connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                                       [time + Int64(index), input.0])
            try insert(fixture.connection, root: rootA, session: sessionA, action: "write_file",
                       path: rootA + "/" + input.0, at: time + 100 + Int64(index), message: input.0)
        }
        try fixture.connection.run("UPDATE messages SET role = CAST(? AS TEXT) WHERE id = ? COLLATE BINARY",
                                   [Blob(bytes: [0xff]), "malformed-role"])
        try fixture.connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY",
                                   [Int64(253_402_300_800), "invalid-time"])
        try insert(fixture.connection, root: rootA, session: sessionA, action: "write_file",
                   path: rootA + "/missing", at: time + 106, message: "missing-message")

        let read = try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        let rows = Dictionary(uniqueKeysWithValues: journal.rows.map { ($0.displayPath, $0) })
        #expect(rows.count == 6)
        let user = try #require(rows["user"])
        #expect(user.messageID == "user" && user.sourceRole == .user)
        #expect(user.sourceMessageUTC == "2024-01-01T00:00:00Z")
        #expect(user.recordedUTC == "2024-01-01T00:01:40Z")
        #expect(rows["assistant"]?.sourceRole == .assistant)
        #expect(rows["assistant"]?.sourceMessageUTC == "2024-01-01T00:00:01Z")
        #expect(rows["system"]?.sourceRole == .system)
        #expect(rows["system"]?.sourceMessageUTC == "2024-01-01T00:00:02Z")
        let malformed = try #require(rows["malformed-role"])
        #expect(malformed.messageID == "malformed-role" && malformed.sourceRole == nil)
        #expect(malformed.sourceMessageUTC == "2024-01-01T00:00:03Z")
        let invalidTime = try #require(rows["invalid-time"])
        #expect(invalidTime.messageID == "invalid-time" && invalidTime.sourceRole == .assistant)
        #expect(invalidTime.sourceMessageUTC == nil)
        let missing = try #require(rows["missing"])
        #expect(missing.messageID == nil && missing.sourceRole == nil && missing.sourceMessageUTC == nil)
        #expect(!String(describing: journal).contains("PRIVATE-"))
    }

    @Test("The existing selected-file journal and recorded route metadata form a bounded chronology without inferred events")
    func recordedChronology() throws {
        let fixture = try makeFixture()
        let chat = "chat-é", alias = "chat-e\u{301}"
        try #require(chat == alias && !chat.utf8.elementsEqual(alias.utf8))
        try fixture.db.insertSession(id: chat, projectId: rootA, title: "Chronology A", directory: rootA)
        try fixture.db.insertSession(id: alias, projectId: rootB, title: "Chronology B", directory: rootB)
        let source = "recorded-message"
        try fixture.db.insertMessage(id: source, sessionId: chat, role: "user", content: "PRIVATE-SOURCE")
        try fixture.connection.run("UPDATE messages SET created_at = ? WHERE id = ? COLLATE BINARY", [time + 1, source])
        try insert(fixture.connection, root: rootA, session: chat, action: "edit_file",
                   path: rootA + "/recorded.swift", at: time + 3, message: source)
        try insert(fixture.connection, root: rootA, session: chat, action: "append_file",
                   path: rootA + "/undated.txt", at: 253_402_300_800)
        try insert(fixture.connection, root: rootA, session: alias, action: "write_file",
                   path: rootA + "/foreign.txt", at: time + 4)
        let selectedScope = try #require(scope(chat, rootA))
        let read = try fixture.db.readPassiveRecordedFileJournal(scope: selectedScope, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        let failed = syntheticRoute(chat, role: .execution, start: time, end: time + 2, error: "PRIVATE-ERROR")
        let completed = syntheticRoute(chat, role: .review, start: time + 3, end: time + 4)
        let incomplete = syntheticRoute(chat, role: .planning, start: time + 5)
        let undatedError = syntheticRoute(chat, role: .execution, start: time + 6, error: "PRIVATE-ERROR")
        let foreign = syntheticRoute(alias, role: .research, start: time + 2, end: time + 3)
        // Fictional entries round-trip through the existing persisted-record
        // Codable format without touching UserDefaults or a user profile.
        let recorded = [incomplete, failed, foreign, completed, undatedError]
        let encoded = try JSONEncoder().encode(recorded)
        let decoded = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: encoded)
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: chat, entries: decoded)
        #expect(routes.records.count == 4)
        let chronology = try #require(PassiveRecordedChronology(journal: journal, routes: routes))
        #expect(chronology.dated.map(\.utc) == [
            "2024-01-01T00:00:00Z", "2024-01-01T00:00:02Z",
            "2024-01-01T00:00:03Z", "2024-01-01T00:00:03Z",
            "2024-01-01T00:00:04Z", "2024-01-01T00:00:05Z",
            "2024-01-01T00:00:06Z"])
        #expect(chronology.undated.count == 2)
        if case .routeOutcome(let error) = chronology.dated[1].record {
            #expect(error.outcome == .errorRecorded && error.recordedNodeID == failed.id)
            #expect(error.recordedIntervalSeconds == 2)
        } else { Issue.record("Expected recorded route error before the file operation") }
        if case .fileOperation(let file) = chronology.dated[3].record {
            #expect(file.displayPath == "recorded.swift" && file.sourceRole == .user)
            #expect(file.sourceMessageUTC == "2024-01-01T00:00:01Z")
            #expect(file.recordedUTC == "2024-01-01T00:00:03Z")
        } else { Issue.record("Expected the real file operation at the tied timestamp") }
        if case .routeOutcome(let completed) = chronology.dated[4].record {
            #expect(completed.recordedIntervalSeconds == 1 && completed.outcome == .completionRecorded)
        } else { Issue.record("Expected recorded route completion interval") }
        if case .routeStart(let route) = chronology.dated[5].record {
            #expect(route.outcome == .noTerminalRecord && route.role == .planning && route.recordedIntervalSeconds == nil)
        } else { Issue.record("Unfinished record must not become a terminal event") }
        if case .routeOutcome(let error) = chronology.undated[0].record {
            #expect(error.outcome == .errorRecorded && error.finishUTC == nil && error.recordedIntervalSeconds == nil)
        } else { Issue.record("Untimed error must remain undated") }
        #expect(Set((chronology.dated + chronology.undated).map(\.id)).count == 9)
        let description = String(describing: chronology)
        #expect(!description.contains("PRIVATE-") && !description.contains("foreign.txt"))
        let aliasRoutes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: alias, entries: decoded)
        #expect(PassiveRecordedChronology(journal: journal, routes: aliasRoutes) == nil)

        let many = (0..<55).map { index in
            syntheticRoute(chat, role: .planning, start: time + Int64(index), end: time + 60)
        }
        let bounded = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: chat, entries: many)
        #expect(bounded.records.count == 50 && bounded.omittedOlderSuppliedRecords)
        #expect(bounded.records.first?.recordedNodeID == many[5].id)
        let combined = try #require(PassiveRecordedChronology(journal: journal, routes: bounded))
        #expect(combined.dated.count == 101 && combined.undated.count == 1)
        #expect(combined.hasLimitedOrOmittedRecords)
    }

    @Test("Stored fractional route timestamps are visible and sorted without inventing subsecond file times")
    func recordedSameSecondOrder() throws {
        let fixture = try makeFixture()
        let selection = try #require(scope(sessionA, rootA))
        for name in ["first.txt", "second.txt"] {
            try insert(fixture.connection, root: rootA, session: sessionA, action: "write_file",
                       path: rootA + "/" + name, at: time)
        }
        let journal = try #require(try fixture.db.readPassiveRecordedFileJournal(
            scope: selection, expectedGeneration: fixture.generation))
        try #require(journal.rows.count == 2)
        let exactSecond = fractionalRoute(.dispatch, start: 0)
        let a = fractionalRoute(.execution, start: 0.125, finish: 0.875)
        let b = fractionalRoute(.review, start: 0.25, finish: 0.375)
        let sameInstant = fractionalRoute(.planning, start: 0.25)
        let invalidFinish = syntheticRoute(sessionA, role: .execution, start: time + 1,
                                           end: 253_402_300_800, error: "PRIVATE-ERROR")
        let encoded = try JSONEncoder().encode([a, b, sameInstant, invalidFinish, exactSecond])
        let decoded = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: encoded)
        let routes = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: sessionA, entries: decoded)
        try #require(routes.records.count == 5)
        let chronology = try #require(PassiveRecordedChronology(journal: journal, routes: routes))

        #expect(chronology.dated.map(\.record) == [
            .routeStart(routes.records[4]), .routeStart(routes.records[0]),
            .routeStart(routes.records[1]), .routeStart(routes.records[2]),
            .routeOutcome(routes.records[1]), .routeOutcome(routes.records[0]),
            .fileOperation(journal.rows[1]), .fileOperation(journal.rows[0]), .routeStart(routes.records[3])
        ])
        #expect(chronology.dated.map(\.utc) == [
            "2024-01-01T00:00:00Z", "2024-01-01T00:00:00.125Z",
            "2024-01-01T00:00:00.25Z", "2024-01-01T00:00:00.25Z",
            "2024-01-01T00:00:00.375Z", "2024-01-01T00:00:00.875Z",
            "2024-01-01T00:00:00Z", "2024-01-01T00:00:00Z", "2024-01-01T00:00:01Z"
        ])
        let detail = RoutingJournalTimelinePresentation.rows(sessionID: sessionA, entries: decoded)
        #expect(detail.map(\.startUTC) == routes.records.map(\.startUTC))
        #expect(detail.map(\.finishUTC) == routes.records.map(\.finishUTC))
        #expect(chronology.undated.map(\.record) == [.routeOutcome(routes.records[3])])
        #expect(chronology.undated.allSatisfy { $0.utc == nil })
        #expect(routes.records[3].finishUTC == nil)
        #expect(!String(describing: chronology).contains("PRIVATE-"))
    }

    /// - Input: fictional offsets from the stored fixture second. - Output: one route DTO.
    /// - What: no provider calls or real persistence. - Dependencies: existing route record model.
    private func fractionalRoute(_ role: ModelRole, start: TimeInterval,
                                 finish: TimeInterval? = nil) -> TurnRouteJournalEntry {
        let second = TimeInterval(time)
        return .init(id: UUID().uuidString, sessionID: sessionA, role: role,
            assignment: .init(providerID: "PRIVATE-PROVIDER", modelID: "PRIVATE-MODEL"),
            startedAt: Date(timeIntervalSince1970: second + start),
            finishedAt: finish.map { Date(timeIntervalSince1970: second + $0) }, inputArtifacts: [])
    }

    @Test("Recorded route wall intervals preserve zero and fractions but never invent invalid or missing durations")
    func recordedWallIntervals() throws {
        let zero = syntheticRoute(sessionA, role: .execution, start: time, end: time)
        let reversed = syntheticRoute(sessionA, role: .execution, start: time + 1, end: time)
        let invalidEnd = syntheticRoute(sessionA, role: .execution, start: time, end: 253_402_300_800)
        let invalidStart = syntheticRoute(sessionA, role: .execution, start: -62_135_596_801, end: time)
        let unfinished = syntheticRoute(sessionA, role: .planning, start: time)
        let missingErrorEnd = syntheticRoute(sessionA, role: .execution, start: time, error: "PRIVATE-ERROR")
        let fraction = TurnRouteJournalEntry(id: UUID().uuidString, sessionID: sessionA,
            role: .review, assignment: ModelAssignment(providerID: "PRIVATE-PROVIDER", modelID: "PRIVATE-MODEL"),
            startedAt: Date(timeIntervalSince1970: TimeInterval(time) + 0.25),
            finishedAt: Date(timeIntervalSince1970: TimeInterval(time) + 0.75), inputArtifacts: ["PRIVATE-ARTIFACT"])
        let entries = [zero, reversed, invalidEnd, invalidStart, unfinished, missingErrorEnd, fraction]
        let stored = try JSONDecoder().decode([TurnRouteJournalEntry].self, from: JSONEncoder().encode(entries))
        let snapshot = RoutingJournalTimelinePresentation.chronologySnapshot(sessionID: sessionA, entries: stored)
        let detail = RoutingJournalTimelinePresentation.rows(sessionID: sessionA, entries: stored)
        #expect(snapshot.records.map(\.recordedIntervalSeconds) == [0, nil, nil, nil, nil, nil, 0.5])
        #expect(snapshot.records.map(\.recordedIntervalSeconds) == detail.map(\.recordedIntervalSeconds))
        #expect(snapshot.records[4].outcome == .noTerminalRecord && snapshot.records[5].outcome == .errorRecorded)
        #expect(!String(describing: snapshot).contains("PRIVATE-"))
    }

    /// - Input: fictional stored record metadata. - Output: one typed route fixture.
    /// - What: no provider, tool execution or persistent settings access.
    /// - Dependencies: existing recorded route DTO.
    private func syntheticRoute(_ sessionID: String, role: ModelRole, start: Int64,
                                end: Int64? = nil, error: String? = nil) -> TurnRouteJournalEntry {
        TurnRouteJournalEntry(id: UUID().uuidString, sessionID: sessionID, role: role,
            assignment: ModelAssignment(providerID: "PRIVATE-PROVIDER", modelID: "PRIVATE-MODEL"),
            startedAt: Date(timeIntervalSince1970: TimeInterval(start)),
            finishedAt: end.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            inputArtifacts: ["PRIVATE-ARTIFACT"], result: "PRIVATE-RESULT",
            rawResponses: ["PRIVATE-RAW"], error: error)
    }

    @Test("Missing journal table is unknown, existing empty selected journal is empty")
    func absentIsNotEmpty() throws {
        let db = DatabaseManager.createInMemory()
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try db.insertProject(id: rootA, name: "Synthetic A", path: rootA)
        try db.insertSession(id: sessionA, projectId: rootA, title: "Synthetic", directory: rootA)
        let a = try #require(scope(sessionA, rootA))
        #expect(try db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: generation) == nil)
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "undo_stack")
        let rows = try SQLiteSafeQuery.rows(connection.prepare(
            "SELECT name FROM sqlite_master WHERE name = ?", [table]))
        #expect(rows.isEmpty, "Reader must not create the missing table")
        try createJournal(connection, root: rootA)
        let read = try db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: generation)
        let journal = try #require(read)
        #expect(journal.rows.isEmpty && !journal.hasEarlierRecords && !journal.hasOmittedPaths)
    }

    @Test("At most latest 50 stable timestamp/rowid records, no snapshot or command fields")
    func boundedMetadata() throws {
        let fixture = try makeFixture()
        let a = try #require(scope(sessionA, rootA))
        for item in 0..<55 {
            try insert(fixture.connection, root: rootA, session: sessionA, action: "append_file",
                       path: rootA + "/file-\(item).txt", at: time)
        }
        let read = try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        #expect(journal.rows.count == 50 && journal.hasEarlierRecords && !journal.hasOmittedPaths)
        #expect(journal.rows.first?.displayPath == "file-54.txt")
        #expect(journal.rows.last?.displayPath == "file-5.txt")
        #expect(!String(describing: journal).contains("PRIVATE-SNAPSHOT"))
    }

    @Test("Stale generation, mismatching workspace, invalid root and unknown association fail closed")
    func generationAndScope() throws {
        let fixture = try makeFixture()
        let a = try #require(scope(sessionA, rootA))
        let other = DatabaseManager.createInMemory()
        let foreignGeneration = try #require(other.startupReadReceipt)
        #expect(try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: foreignGeneration) == nil)
        #expect(PassiveRecordedFileJournalScope(sessionID: sessionA, projectRoot: rootA, workspaceRoot: rootB) == nil)
        #expect(scope(sessionA, "/synthetic/../outside") == nil)
        #expect(scope(sessionA, "/") == nil && scope("", rootA) == nil)
        fixture.db.db = fixture.db.db
        #expect(fixture.db.startupReadReceipt == nil)
        #expect(try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation) == nil)
    }

    @Test("Unicode-equivalent chat IDs and delayed cross-scene delivery cannot alias")
    func exactChatAndSceneDelivery() throws {
        let fixture = try makeFixture()
        let nfc = "chat-é"
        let nfd = "chat-e\u{301}"
        #expect(nfc == nfd && !nfc.utf8.elementsEqual(nfd.utf8))
        try fixture.db.insertSession(id: nfc, projectId: rootA, title: "Synthetic exact A", directory: rootA)
        try fixture.db.insertSession(id: nfd, projectId: rootB, title: "Synthetic exact B", directory: rootB)
        try insert(fixture.connection, root: rootA, session: nfc, action: "write_file", path: rootA + "/only-A", at: time)
        try insert(fixture.connection, root: rootA, session: nfd, action: "write_file", path: rootA + "/alias", at: time + 1)
        try insert(fixture.connection, root: rootB, session: nfd, action: "write_file", path: rootB + "/only-B", at: time)
        let a = try #require(scope(nfc, rootA))
        let b = try #require(scope(nfd, rootB))
        let wrong = try #require(scope(nfd, rootA))
        let readA = try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let readB = try fixture.db.readPassiveRecordedFileJournal(scope: b, expectedGeneration: fixture.generation)
        let snapshotA = try #require(readA)
        let snapshotB = try #require(readB)
        #expect(snapshotA.rows.map(\.displayPath) == ["only-A"])
        #expect(snapshotB.rows.map(\.displayPath) == ["only-B"])
        #expect(try fixture.db.readPassiveRecordedFileJournal(scope: wrong, expectedGeneration: fixture.generation) == nil)
        let sceneA = UUID(), sceneB = UUID(), requestA = UUID(), requestB = UUID()
        let selectionA = UUID(), selectionAfterRoundTrip = UUID()
        let bridgeIdentity = ObjectIdentifier(fixture.db)
        let authority = PassiveRecordedFileJournalDeliveryAuthority(sceneID: sceneA, requestID: requestA,
            selectionGeneration: selectionA, scope: a, generation: fixture.generation, bridgeIdentity: bridgeIdentity)
        #expect(authority.admits(snapshotA, pendingRequestID: requestA, sceneID: sceneA, selectionGeneration: selectionA, scope: a,
                                 generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        #expect(!authority.admits(snapshotA, pendingRequestID: requestA, sceneID: sceneB, selectionGeneration: selectionA, scope: a,
                                  generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        #expect(!authority.admits(snapshotA, pendingRequestID: requestB, sceneID: sceneA, selectionGeneration: selectionA, scope: a,
                                  generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        #expect(!authority.admits(snapshotB, pendingRequestID: requestA, sceneID: sceneA, selectionGeneration: selectionA, scope: a,
                                  generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        #expect(!authority.admits(snapshotA, pendingRequestID: requestA, sceneID: sceneA,
                                  selectionGeneration: selectionAfterRoundTrip, scope: a,
                                  generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        #expect(!authority.matchesOwner(sceneID: sceneA, selectionGeneration: selectionA, scope: wrong,
                                        generation: fixture.generation, bridgeIdentity: bridgeIdentity))
        let other = DatabaseManager.createInMemory()
        let foreign = try #require(other.startupReadReceipt)
        #expect(!authority.matchesOwner(sceneID: sceneA, selectionGeneration: selectionA, scope: a,
                                        generation: foreign, bridgeIdentity: bridgeIdentity))
        #expect(!authority.matchesOwner(sceneID: sceneA, selectionGeneration: selectionA, scope: a,
                                        generation: fixture.generation, bridgeIdentity: ObjectIdentifier(other)))
    }

    @Test("Malformed SQLite TEXT bytes cannot become a valid reported path or message association")
    func malformedStoredBytesFailClosed() throws {
        let fixture = try makeFixture()
        let a = try #require(scope(sessionA, rootA))
        let validID = "valid-message"
        let replacementID = "message-\u{FFFD}"
        try fixture.db.insertMessage(id: validID, sessionId: sessionA, role: "assistant", content: "PRIVATE")
        try fixture.db.insertMessage(id: replacementID, sessionId: sessionA, role: "assistant", content: "PRIVATE")

        // SQLite Blob -> TEXT casts preserve raw bytes; binding a Swift String
        // with NUL could truncate before the actual reader has a chance to reject.
        let nulPath = Array((rootA + "/valid-prefix.txt").utf8) + [0] + Array("/../outside".utf8)
        let invalidPath = Array((rootA + "/invalid-").utf8) + [0xff]
        let nulMetadata = Array("{\"messageId\":\"valid-message\"}".utf8) + [0] + Array("trailing".utf8)
        let invalidMetadata = Array("{\"messageId\":\"message-".utf8) + [0xff] + Array("\"}".utf8)
        try insertRawText(fixture.connection, pathBytes: nulPath, metadataBytes: nil, at: time)
        try insertRawText(fixture.connection, pathBytes: invalidPath, metadataBytes: nil, at: time + 1)
        try insertRawText(fixture.connection, pathBytes: Array((rootA + "/nul-meta.txt").utf8),
                          metadataBytes: nulMetadata, at: time + 2)
        try insertRawText(fixture.connection, pathBytes: Array((rootA + "/invalid-meta.txt").utf8),
                          metadataBytes: invalidMetadata, at: time + 3)
        let read = try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        #expect(journal.hasOmittedPaths)
        #expect(journal.rows.map(\.displayPath) == ["invalid-meta.txt", "nul-meta.txt"])
        #expect(journal.rows.allSatisfy { $0.messageID == nil })
    }

    @Test("Exact 4096-byte path and metadata boundary accepts valid bytes, rejects 4097")
    func exactByteLimits() throws {
        let fixture = try makeFixture()
        let a = try #require(scope(sessionA, rootA))
        let messageID = "bounded-message"
        try fixture.db.insertMessage(id: messageID, sessionId: sessionA, role: "assistant", content: "PRIVATE")
        // Include one two-byte UTF8 scalar: the limit is bytes, not characters.
        let prefix = Array((rootA + "/").utf8)
        let path4096 = prefix + [0xc3, 0xa9] + Array(repeating: UInt8(0x61), count: 4_096 - prefix.count - 2)
        let path4097 = path4096 + [0x62]
        let expectedRelative = String(decoding: path4096.dropFirst(prefix.count), as: UTF8.self)
        let metaPrefix = Array("{\"messageId\":\"bounded-message\",\"padding\":\"".utf8)
        let metaSuffix = Array("\"}".utf8)
        let meta4096 = metaPrefix + [0xc3, 0xa9] + Array(repeating: UInt8(0x61), count: 4_096 - metaPrefix.count - metaSuffix.count - 2) + metaSuffix
        let meta4097 = metaPrefix + [0xc3, 0xa9] + Array(repeating: UInt8(0x61), count: 4_097 - metaPrefix.count - metaSuffix.count - 2) + metaSuffix
        #expect(path4096.count == 4_096 && path4097.count == 4_097)
        #expect(meta4096.count == 4_096 && meta4097.count == 4_097)
        try insertRawText(fixture.connection, pathBytes: path4096, metadataBytes: nil, at: time)
        try insertRawText(fixture.connection, pathBytes: path4097, metadataBytes: nil, at: time + 1)
        try insertRawText(fixture.connection, pathBytes: Array((rootA + "/exact-meta.txt").utf8),
                          metadataBytes: meta4096, at: time + 2)
        try insertRawText(fixture.connection, pathBytes: Array((rootA + "/long-meta.txt").utf8),
                          metadataBytes: meta4097, at: time + 3)
        let read = try fixture.db.readPassiveRecordedFileJournal(scope: a, expectedGeneration: fixture.generation)
        let journal = try #require(read)
        #expect(journal.hasOmittedPaths)
        #expect(journal.rows.map(\.displayPath) == ["long-meta.txt", "exact-meta.txt", expectedRelative])
        #expect(journal.rows.map(\.messageID) == [nil, messageID, nil])
    }

    /// - Input: malformed byte strings for explicitly synthetic SQLite TEXT columns.
    /// - Output: one in-memory record retaining the raw bytes rather than Swift C strings.
    /// - What: exercises the actual production BLOB decoding boundary; no files.
    /// - Dependencies: SQLite CAST and Blob bindings.
    private func insertRawText(_ connection: Connection, pathBytes: [UInt8],
                               metadataBytes: [UInt8]?, at: Int64) throws {
        let table = ProjectTableNamespace.tableName(projectID: rootA, base: "undo_stack")
        let values: [Binding?] = [UUID().uuidString, sessionA, Blob(bytes: pathBytes),
                                  metadataBytes.map { Blob(bytes: $0) }, at]
        try connection.run("""
            INSERT INTO "\(table)" (id,session_id,action_type,target_path,metadata,created_at,can_undo)
            VALUES (?,?,'write_file',CAST(? AS TEXT),CAST(? AS TEXT),?,1)
            """, values)
    }

    private func scope(_ id: String, _ root: String) -> PassiveRecordedFileJournalScope? {
        .init(sessionID: id, projectRoot: root, workspaceRoot: root)
    }

    /// - Input: isolated fictional project and session fixture.
    /// - Output: prepared in-memory database and two synthetic namespace tables.
    /// - What: no real profile/files or production connection opening.
    /// - Dependencies: actual DatabaseManager schema and test-only metadata setup.
    private func makeFixture() throws -> (db: DatabaseManager, connection: Connection, generation: DatabaseStartupReadReceipt) {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try db.insertProject(id: rootA, name: "Synthetic A", path: rootA)
        try db.insertProject(id: rootB, name: "Synthetic B", path: rootB)
        try db.insertSession(id: sessionA, projectId: rootA, title: "Synthetic A", directory: rootA)
        try db.insertSession(id: sessionB, projectId: rootB, title: "Synthetic B", directory: rootB)
        try createJournal(connection, root: rootA)
        try createJournal(connection, root: rootB)
        return (db, connection, generation)
    }

    /// - Input: isolated fixture connection and fictional root.
    /// - Output: synthetic existing namespaced undo table matching stored metadata shape.
    /// - What: a test-only schema never touches real files or production DDL.
    /// - Dependencies: actual ProjectTableNamespace and SQLite.
    private func createJournal(_ connection: Connection, root: String) throws {
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        try connection.execute("""
            CREATE TABLE "\(table)" (
              id TEXT PRIMARY KEY, session_id TEXT NOT NULL, action_type TEXT NOT NULL,
              target_path TEXT, snapshot_id TEXT, metadata TEXT, created_at INTEGER NOT NULL,
              can_undo INTEGER NOT NULL)
            """)
    }

    /// - Input: fictional recorded operation metadata.
    /// - Output: inserts only into explicitly created in-memory test table.
    /// - What: no tool execution, file write, actual undo or data from user.
    /// - Dependencies: SQLite bindings and synthetic message metadata.
    private func insert(_ connection: Connection, root: String, session: String, action: String,
                        path: String, at: Int64, message: String? = nil) throws {
        let table = ProjectTableNamespace.tableName(projectID: root, base: "undo_stack")
        let metadata = try message.map { id in
            String(decoding: try JSONSerialization.data(withJSONObject: ["messageId": id]), as: UTF8.self)
        }
        let values: [Binding?] = [UUID().uuidString, session, action, path,
                                  "PRIVATE-SNAPSHOT", metadata, at, Int64(1)]
        try connection.run("INSERT INTO \"\(table)\" VALUES (?,?,?,?,?,?,?,?)", values)
    }
}
