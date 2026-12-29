import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Ordinary stored chronology projection")
struct OrdinaryStoredHistoryProjectionTests {
    private typealias Wire = OrdinaryWireHistory
    private typealias Projection = OrdinaryStoredHistoryProjection

    @Test("Complete historical rows and actual tool cards preserve order, nils and observed empty results")
    func historicalOrderAndToolValues() throws {
        let f = try Fixture()
        let db = f.database
        for index in 0..<70 {
            try f.insert("request-\(index)", role: "user", content: "Question \(index)")
            try f.insert("answer-\(index)", role: "assistant", content: "Answer \(index)")
        }
        let id = "answer-0"
        try db.insertMessagePart(id: "earlier-text", messageId: id, type: "text",
                                 content: "Before", sequenceOrder: 0)
        try db.insertMessagePart(id: "legacy-missing", messageId: id, type: "tool_call",
                                 toolResult: nil, sequenceOrder: 1)
        try db.insertMessagePart(id: "legacy-empty", messageId: id, type: "tool_call",
                                 toolName: "", toolArgs: "", toolResult: "", toolCallId: "", sequenceOrder: 2)
        try db.insertMessagePart(id: "exact-observed", messageId: id, type: "tool_call",
                                 toolName: "list_dir", toolArgs: #"{"path":"fixture"}"#,
                                 toolResult: "recorded result", toolCallId: "one", sequenceOrder: 3)
        try db.insertMessagePart(id: "legacy-display-reasoning", messageId: id, type: "reasoning",
                                 content: "REASONING-NOT-CAPTURED-WIRE", sequenceOrder: 4)
        try db.insertMessagePart(id: "legacy-display-context", messageId: id, type: "compiled_context",
                                 content: "OLD-COMPILED-CONTEXT", sequenceOrder: 5)
        try db.insertMessagePart(id: "final-text", messageId: id, type: "text",
                                 content: "Answer 0", sequenceOrder: 6)

        try f.insert("old-compaction", role: "system", content: "[Conversation summary]\nPrevious visible facts")
        let different = "assistant-different"
        try f.insert(different, role: "assistant", content: "Raw body not equal to visible timeline")
        try db.insertMessagePart(id: "different-display", messageId: different, type: "text",
                                 content: "Display text", sequenceOrder: 0)
        try f.insert("interrupted", role: "assistant", content: "Partial",
                     metadata: #"{"wasInterrupted":true}"#, finished: true)
        try f.insert("unfinished", role: "assistant", content: "", finished: false)

        let prepared = try f.prepare(boundary: .beforeUserAppend)
        #expect(prepared.prior.count == 144)
        guard case .historical(let firstAnswer) = prepared.prior[1] else {
            Issue.record("Legacy tool timeline promoted to exact provider capture")
            return
        }
        #expect(firstAnswer.rowID == "answer-0" && firstAnswer.pieces.count == 5)
        guard case .content(let before) = firstAnswer.pieces[0],
              case .tool(let missing) = firstAnswer.pieces[1],
              case .tool(let empty) = firstAnswer.pieces[2],
              case .tool(let observed) = firstAnswer.pieces[3],
              case .content(let after) = firstAnswer.pieces[4] else {
            Issue.record("Legacy timeline order was changed")
            return
        }
        #expect(before.text == "Before" && after.text == "Answer 0")
        #expect(missing.name == nil && missing.recordedID == nil
                && missing.recordedArguments == nil && missing.recordedResult == nil && missing.resultKind == nil)
        #expect(empty.name == "" && empty.recordedID == "" && empty.recordedArguments == ""
                && empty.recordedResult == "" && empty.resultKind == nil)
        #expect(observed.name == "list_dir" && observed.recordedID == "one"
                && observed.recordedArguments == #"{"path":"fixture"}"# && observed.recordedResult == "recorded result")
        #expect(prepared.displayOnlyParts.map(\.recordID) == ["legacy-display-reasoning", "legacy-display-context"])

        let wire = try Wire.project(prepared.prior, currentUser: prepared.currentUser,
                                    systemPrompt: "Current harness", dialect: .native)
        #expect(wire.filter { $0.message.role == "system" }.map(\.message.content) == ["Current harness"])
        #expect(wire.filter { $0.message.role == "assistant" && $0.message.content == "Answer 0" }.count == 1)
        #expect(wire.last?.message.content == "Current human")
        #expect(wire.allSatisfy { $0.message.toolCalls == nil && $0.message.toolCallID == nil })
        #expect(wire.contains { $0.provenance == .historical && $0.message.content.contains("recorded result") })
        #expect(wire.contains { $0.provenance == .historical && $0.message.content.contains("Conversation summary") })
        #expect(wire.contains { $0.provenance == .historical && $0.message.content.contains("Raw body not equal") })
        #expect(wire.contains { $0.provenance == .historical && $0.message.content.contains("legacyInterrupted") })
        #expect(wire.contains { $0.provenance == .historical && $0.message.content.contains("unfinishedRow") })
        #expect(!wire.contains { $0.message.content.contains("REASONING-NOT-CAPTURED")
                               || $0.message.content.contains("OLD-COMPILED-CONTEXT") })
    }

    @Test("Persisted latest current human is admitted once, not by arbitrary last-row dropping")
    func exactUserBoundary() throws {
        let f = try Fixture()
        try f.insert("old-human", role: "user", content: "Previous")
        try f.insert("old-answer", role: "assistant", content: "Result")
        let absent = try f.prepare(boundary: .beforeUserAppend)
        #expect(absent.prior.count == 2)
        #expect(throws: Projection.Failure.missingCurrentRow) {
            try f.prepare(boundary: .persistedLatestUser(rawAuthoredText: "Current human"))
        }
        try f.insert("current", role: "user", content: "Current human")
        #expect(throws: Projection.Failure.unexpectedCurrentRow) { try f.prepare(boundary: .beforeUserAppend) }
        #expect(throws: Projection.Failure.currentContentChanged) {
            try f.prepare(boundary: .persistedLatestUser(rawAuthoredText: "Edited"))
        }
        let saved = try f.prepare(boundary: .persistedLatestUser(rawAuthoredText: "Current human"))
        let wire = try Wire.project(saved.prior, currentUser: saved.currentUser, systemPrompt: nil, dialect: .native)
        #expect(wire.map(\.message.content) == ["Previous", "Result", "Current human"])

        try f.insert("retry-assistant", role: "assistant", content: "Partial with earlier tool results", finished: false)
        #expect(throws: Projection.Failure.unexpectedTrailingRows) {
            try f.prepare(boundary: .persistedLatestUser(rawAuthoredText: "Current human"))
        }
        let alias = OrdinaryStoredHistoryOwner(sessionID: f.owner.sessionID,
            storedProjectID: "other", storedDirectory: f.owner.storedDirectory)
        #expect(throws: Projection.Failure.ownerChanged) {
            try f.prepare(boundary: .beforeUserAppend, expectedOwner: alias)
        }
        let foreign = Wire.CurrentUser(sessionID: "other-chat", rowID: "current", content: .init("Current human"))
        #expect(throws: Projection.Failure.invalidCurrentUser) {
            try f.prepare(boundary: .beforeUserAppend, currentUser: foreign)
        }
    }

    @Test("Exact current assistant placeholder and known host notice can be removed, never an executed card")
    func initialTurnBoundaryAndScope() throws {
        let f = try Fixture()
        try f.insert("prior-user", role: "user", content: "Earlier")
        try f.insert("current", role: "user", content: "Current human")
        try f.insert("notice", role: "system", content: "Known generated notice")
        try f.insert("new-assistant", role: "assistant", content: "", finished: false)
        let scope = try f.database.readOrdinaryHistoryScope(sessionID: f.owner.sessionID,
            expectedDirectory: f.owner.storedDirectory, expectedGeneration: f.storage.generation)
        #expect(scope.owner == f.owner && scope.storage == f.storage)
        #expect(throws: OrdinaryStoredHistoryReadError.ownerNotFound) {
            try f.database.readOrdinaryHistoryScope(sessionID: f.owner.sessionID,
                expectedDirectory: f.owner.storedDirectory + "/stale", expectedGeneration: f.storage.generation)
        }
        let boundary: Projection.Boundary = .persistedCurrentTurn(rawAuthoredText: "Current human",
            assistantID: "new-assistant", assistantPlaceholderBody: "",
            knownNotices: [.init(rowID: "notice", content: "Known generated notice")])
        let prepared = try f.prepare(boundary: boundary)
        #expect(prepared.prior.count == 1)
        let wire = try Wire.project(prepared.prior, currentUser: prepared.currentUser,
                                    systemPrompt: nil, dialect: .native)
        #expect(wire.map(\.message.content) == ["Earlier", "Current human"])
        #expect(throws: Projection.Failure.unexpectedTrailingRows) {
            try f.prepare(boundary: .persistedCurrentTurn(rawAuthoredText: "Current human",
                assistantID: "new-assistant", assistantPlaceholderBody: "",
                knownNotices: [.init(rowID: "notice", content: "different")]))
        }
        try f.database.insertMessagePart(id: "executed", messageId: "new-assistant", type: "tool_call",
            toolName: "inspect", toolResult: "Already executed", sequenceOrder: 0)
        #expect(throws: Projection.Failure.unexpectedTrailingRows) { try f.prepare(boundary: boundary) }
    }

    @Test("Historical user text is one authored message and exact persisted image without a filesystem read")
    func userTextAndAttachment() throws {
        let f = try Fixture()
        try f.insert("old-human", role: "user", content: "Human body")
        try f.database.insertMessagePart(id: "different-text", messageId: "old-human", type: "text",
                                         content: "Conflicting display text", sequenceOrder: 0)
        try f.database.insertMessagePart(id: "historical-image", messageId: "old-human", type: "image",
                                         content: "image/png|YWJj", sequenceOrder: 1)
        let prepared = try f.prepare(boundary: .beforeUserAppend)
        let wire = try Wire.project(prepared.prior, currentUser: prepared.currentUser,
                                    systemPrompt: nil, dialect: .native)
        #expect(wire.count == 3 && wire[0].provenance == .human && wire[1].provenance == .historical)
        #expect(wire[0].message.content == "Human body")
        #expect(wire[0].message.parts == [.text("Human body"), .imageURL("data:image/png;base64,YWJj")])
        #expect(wire[1].message.content.contains("Conflicting display text"))
        #expect(wire[1].message.content.contains("displayTextMismatch"))
        #expect(wire[2].message.content == "Current human")
    }

    @Test("Caller-supplied ledgers cannot replace persisted originals, including edited and retried same IDs")
    func unprovenLedgerCannotReplaceHistory() throws {
        let f = try Fixture()
        try f.insert("old-human", role: "user", content: "Authored prior")
        try f.insert("old-assistant", role: "assistant", content: "Answer")
        try f.database.insertMessagePart(id: "legacy-card", messageId: "old-assistant", type: "tool_call",
                                         toolName: "list_dir", toolArgs: "display args", toolResult: "display result",
                                         toolCallId: "display id", sequenceOrder: 0)
        let owner = Wire.Owner(sessionID: f.owner.sessionID, userID: "old-human",
                               assistantID: "old-assistant", attemptID: UUID())
        let events: [Wire.StampedEvent] = [
            .init(ordinal: 0, event: .user(.init("Authored prior"))),
            .init(ordinal: 1, event: .native(.init(assistant: .init(""),
                calls: [.init(id: "native-id", name: "list_dir", arguments: "{}")],
                results: [.init(callID: "native-id", kind: .observed, wireText: "native result")]))),
            .init(ordinal: 2, event: .assistant(.init("Answer")))
        ]
        let unproven = Wire.Turn(owner: owner, state: .completed, events: events)
        #expect(throws: Projection.Failure.inconsistentRecordedTurn) {
            try f.prepare(boundary: .beforeUserAppend, recordedTurns: [unproven])
        }
        // Even the same assistant/message IDs after a human edit and a
        // new attempt do not authorize replay of an old capture.
        try f.insert("old-human", role: "user", content: "Edited human input")
        try f.insert("old-assistant", role: "assistant", content: "New attempt already underway", finished: false)
        #expect(throws: Projection.Failure.inconsistentRecordedTurn) {
            try f.prepare(boundary: .beforeUserAppend, recordedTurns: [unproven])
        }
        let legacy = try f.prepare(boundary: .beforeUserAppend)
        let legacyWire = try Wire.project(legacy.prior, currentUser: legacy.currentUser,
                                          systemPrompt: nil, dialect: .native)
        #expect(!legacyWire.contains { $0.message.role == "tool" })
        #expect(legacyWire.contains { $0.message.content.contains("display result") })
        #expect(legacyWire.contains { $0.message.content == "Edited human input" })
        #expect(legacyWire.contains { $0.message.content.contains("New attempt already underway") })
    }

    private struct Fixture {
        let database: DatabaseManager
        let sql: Connection
        let storage: LocalCommandStorageStamp
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: "fixture",
                                                storedDirectory: "/synthetic")

        init() throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            database = db
            sql = try #require(db.db)
            let generation = try #require(db.startupReadReceipt)
            storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
            try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID, title: "Fixture",
                                 directory: owner.storedDirectory)
        }

        func insert(_ id: String, role: String, content: String, metadata: String? = nil,
                    finished: Bool = true) throws {
            try database.insertMessage(id: id, sessionId: owner.sessionID, role: role, content: content,
                                       metadata: metadata, isFinished: finished)
            // Force same-second ordering regardless of machine speed.
            try sql.run("UPDATE messages SET created_at = ? WHERE id = ?", Int64(42), id)
        }

        func prepare(boundary: Projection.Boundary, expectedOwner: OrdinaryStoredHistoryOwner? = nil,
                     currentUser: Wire.CurrentUser? = nil, recordedTurns: [Wire.Turn] = []) throws -> Projection.Prepared {
            let snapshot = try database.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
            return try Projection.prepare(snapshot: snapshot, owner: expectedOwner ?? owner,
                expectedStorage: storage, currentUser: currentUser ?? .init(sessionID: owner.sessionID,
                    rowID: "current", content: .init("Current human")),
                boundary: boundary, recordedTurns: recordedTurns)
        }
    }
}
