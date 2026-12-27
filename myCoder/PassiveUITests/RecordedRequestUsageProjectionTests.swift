import Foundation
import SQLite
import Testing
import MyCoderCore
import MyCoderStorage
@testable import MyCoderUI

@Suite("Request-owned recorded API evidence")
struct RecordedRequestUsageProjectionTests {
    private let root = "/synthetic-point-usage"
    private let date = Date(timeIntervalSince1970: 1_730_000_000)

    @Test("Request details restore only their own attempts, keeping zero, unknown and retries separate")
    func requestOwnedAttempts() throws {
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let connection = try #require(db.db)
        let generation = try #require(db.startupReadReceipt)
        try db.insertProject(id: root, name: "Synthetic", path: root)
        for chat in ["chat-A", "chat-B"] {
            try db.insertSession(id: chat, projectId: root, title: chat, directory: root)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: root))
        let scopeA = try scope(for: "chat-A")
        let scopeB = try scope(for: "chat-B")
        let own = try ownedPreparations()
        let adjacent = try otherPreparations(cached: 777, cost: 1.25)
        let foreign = try otherPreparations(cached: 999, cost: 2.5)
        let a = try saveRequest("A1", chat: "chat-A", attempts: own, bridge: bridge)
        let next = try saveRequest("A2", chat: "chat-A", attempts: adjacent, bridge: bridge)
        let b = try saveRequest("B1", chat: "chat-B", attempts: foreign, bridge: bridge)

        try connection.execute("PRAGMA query_only = ON")
        let aDetails = try #require(try db.pointTaskDetails(scope: scopeA, generation: generation, snapshot: a))
        let nextDetails = try #require(try db.pointTaskDetails(scope: scopeA, generation: generation, snapshot: next))
        let bDetails = try #require(try db.pointTaskDetails(scope: scopeB, generation: generation, snapshot: b))
        #expect(aDetails.preparations == own)
        #expect(nextDetails.preparations == adjacent)
        #expect(bDetails.preparations == foreign)
        #expect(try db.pointTaskDetails(scope: scopeB, generation: generation, snapshot: a) == nil)
        #expect(try db.pointTaskDetails(scope: scopeA, generation: generation, snapshot: b) == nil)
        let swapped = snapshot("A1", chat: "chat-A", assistantID: next.assistantID)
        #expect(try db.pointTaskDetails(scope: scopeA, generation: generation, snapshot: swapped) == nil)

        let projected = labels(assistantID: a.assistantID, details: aDetails)
        #expect(projected.rows.map(\.title) == [
            "#1.1 · SSE · Error", "#1.2 · SSE · Response received", "#2.1 · JSON · Response received"
        ])
        #expect(projected.rows.map(\.reports) == [
            [],
            ["#3 · Read from cache 0 · Input 6 · Cost 0.0 USD"],
            ["#1 · Read from cache 7 · Input — · Cost —"]
        ])
        #expect(labels(assistantID: next.assistantID, details: nextDetails).rows.first?.reports == [
            "#1 · Read from cache 777 · Input 1000 · Cost 1.25 USD"
        ])
        #expect(labels(assistantID: b.assistantID, details: bDetails).rows.first?.reports == [
            "#1 · Read from cache 999 · Input 1000 · Cost 2.5 USD"
        ])
        let attemptIDs = own.observations.flatMap { ($0.apiAttempts ?? []).map(\.id) }
        #expect(projected.rows.map(\.id) == attemptIDs)
        #expect(PointTimeline.project(aDetails).dated.compactMap { $0.attempt?.id } == attemptIDs)
        let returned = try #require(try db.pointTaskDetails(scope: scopeA, generation: generation, snapshot: a))
        #expect(labels(assistantID: a.assistantID, details: returned).rows.map(\.reports) == projected.rows.map(\.reports))
        #expect(try connection.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private func ownedPreparations() throws -> RecordedLocalPreparationAttempts {
        let initial = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: date))
        let retry = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
                                                                observedAt: date.addingTimeInterval(4)))
        let explicitZero = try #require(RecordedAPIAttempt.Report(
            event: #"{"id":"synthetic-remote","usage":{"prompt_tokens":6,"prompt_cache_hit_tokens":0,"cost_usd":0}}"#,
            eventNumber: 3))
        let missing = try #require(RecordedAPIAttempt.Report(
            event: #"{"usage":{"prompt_cache_hit_tokens":7}}"#, eventNumber: 1))
        let first = initial.recording([
            .init(ordinal: 1, kind: .stream, startedAt: date.addingTimeInterval(1),
                  finishedAt: date.addingTimeInterval(2), outcome: .failed, reports: []),
            .init(ordinal: 2, kind: .stream, startedAt: date.addingTimeInterval(2),
                  finishedAt: date.addingTimeInterval(3), outcome: .response, reports: [explicitZero])
        ])
        let second = retry.recording([
            .init(ordinal: 1, kind: .completion, startedAt: date.addingTimeInterval(5),
                  finishedAt: date.addingTimeInterval(6), outcome: .response, reports: [missing])
        ])
        return try #require(RecordedLocalPreparationAttempts([first, second]))
    }

    private func otherPreparations(cached: Int, cost: Double) throws -> RecordedLocalPreparationAttempts {
        let initial = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: date))
        let report = try #require(RecordedAPIAttempt.Report(
            event: #"{"usage":{"prompt_tokens":1000,"prompt_cache_hit_tokens":\#(cached),"cost_usd":\#(cost)}}"#,
            eventNumber: 1))
        let attempt = RecordedAPIAttempt(ordinal: 1, kind: .completion, startedAt: date.addingTimeInterval(1),
                                        finishedAt: date.addingTimeInterval(2), outcome: .response, reports: [report])
        return try #require(RecordedLocalPreparationAttempts([initial.recording([attempt])]))
    }

    private func scope(for chat: String) throws -> PassiveRecordedFileJournalScope {
        try #require(PassiveRecordedFileJournalScope(sessionID: chat, projectRoot: root, workspaceRoot: root))
    }

    private func snapshot(_ request: String, chat: String, assistantID: String? = nil) -> PointRequestSnapshot {
        PointRequestSnapshot(requestID: request, userID: "user-" + request, assistantID: assistantID ?? "assistant-" + request,
                             mode: .pointContext, recordedAt: date, sessionID: chat, projectRoot: root,
                             prompt: "Synthetic prompt " + request, materials: [], sources: [], omitted: 0)
    }

    private func saveRequest(_ request: String, chat: String, attempts: RecordedLocalPreparationAttempts,
                             bridge: DatabaseBridge) throws -> PointRequestSnapshot {
        let capture = snapshot(request, chat: chat)
        var metadata = MessageSendInfo(sentAt: date)
        metadata.pointRequest = capture
        let user = Message(id: capture.userID, role: .user, content: "Synthetic prompt " + request,
                           isFinished: true, sendInfo: metadata, timestamp: date)
        let assistant = Message(id: capture.assistantID, role: .assistant, content: "Synthetic answer " + request,
                                isFinished: true, recordedLocalPreparationAttempts: attempts,
                                timestamp: date.addingTimeInterval(7))
        try #require(bridge.saveMessageReportingFailure(user, sessionId: chat))
        try #require(bridge.saveMessageReportingFailure(assistant, sessionId: chat))
        return capture
    }

    private func labels(assistantID: String, details: PointTaskDetails) -> RecordedAPIAttemptLabels {
        // The request overview passes this same metadata-only assistant to the shared detail view.
        let response = Message(id: assistantID, role: .assistant, content: "",
                               recordedLocalPreparationAttempts: details.preparations)
        return RecordedAPIAttemptLabels(message: response, language: .english)
    }
}
