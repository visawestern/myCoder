import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@MainActor
@Suite("Saved point request mode and retry identity contract")
struct PassivePointRequestModeRetryContractTests {
    private let root = "/synthetic-point-mode-retry"
    private let time = Date(timeIntervalSince1970: 1_704_067_200.125)

    @Test("A retry reuses the saved request and assistant, while the next request records its own mode")
    func persistedRequestModesAndRetries() throws {
        let scratch = try TestDatabaseScratch.directory("passive-point-mode-retry")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let fixture = try Fixture(root: root, scratch: scratch)
        let point = request("first", chat: "A", mode: .pointContext, entered: true, date: time)
        let orchestrated = request("second", chat: "A", mode: .orchestrator, entered: false,
                                   date: time.addingTimeInterval(10))
        let foreign = request("first", chat: "B", mode: .orchestrator, entered: true,
                              date: time.addingTimeInterval(20))
        try fixture.save(point.user, chat: "A")
        try fixture.save(point.user, chat: "A")
        let preparations = try saveRetry(for: point, fixture: fixture)
        try fixture.save(orchestrated.user, chat: "A")
        try fixture.save(foreign.user, chat: "B")
        let second = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial,
                                                                  observedAt: orchestrated.capture.recordedAt))
        let secondPreparations = try #require(RecordedLocalPreparationAttempts([second]))
        try fixture.save(Message(id: orchestrated.capture.assistantID, role: .assistant, content: "Second statement",
            isFinished: true, recordedLocalPreparationAttempts: secondPreparations), chat: "A")

        var plainInfo = MessageSendInfo(sentAt: time.addingTimeInterval(30))
        plainInfo.recordedContextCollection = .init(mode: .normal, enteredPointCollection: false,
                                                     observedAt: plainInfo.sentAt)
        let plain = Message(id: "ordinary-user", role: .user, content: "Ordinary synthetic request",
                            isFinished: true, sendInfo: plainInfo)
        let legacyInfo = MessageSendInfo(sentAt: time.addingTimeInterval(31))
        let legacy = Message(id: "legacy-user", role: .user, content: "Historical synthetic request",
                             isFinished: true, sendInfo: legacyInfo)
        try fixture.save(plain, chat: "A")
        try fixture.save(legacy, chat: "A")
        let requirement = try fixture.db.addPointNote(scope: fixture.a, generation: fixture.generation,
            requestID: point.capture.requestID, kind: .requirement, detail: "Check first result")
        let observation = try fixture.db.addPointNote(scope: fixture.a, generation: fixture.generation,
            requestID: point.capture.requestID, kind: .observed, detail: "Local fixture observed", reference: requirement.id)

        try fixture.sql.execute("PRAGMA query_only = ON")
        let writes = fixture.sql.totalChanges
        try expectOwnedHistory(fixture, first: point, next: orchestrated, foreign: foreign,
                               preparations: preparations, secondPreparations: secondPreparations,
                               observation: observation)
        try expectStoredModes(fixture, first: point, next: orchestrated, plain: plain, legacy: legacy)
        #expect(fixture.sql.totalChanges == writes)
        #expect(try fixture.sql.scalar("PRAGMA query_only") as? Int64 == 1)
    }

    private struct Request {
        let capture: PointRequestSnapshot
        let user: Message
    }

    private func request(_ id: String, chat: String, mode: ContextMode, entered: Bool, date: Date) -> Request {
        let prompt = "Synthetic prompt " + id
        let suffix = id + "-" + chat
        let capture = PointRequestSnapshot(requestID: id, userID: "u-" + suffix, assistantID: "a-" + suffix,
            mode: mode, recordedAt: date, sessionID: chat, projectRoot: root, prompt: prompt,
            materials: [], sources: [], omitted: 0)
        var info = MessageSendInfo(sentAt: date)
        info.pointRequest = capture
        info.recordedContextCollection = .init(mode: mode, enteredPointCollection: entered, observedAt: date)
        let row = Message(id: capture.userID, role: .user, content: prompt, isFinished: true, sendInfo: info)
        return .init(capture: capture, user: row)
    }

    private func saveRetry(for request: Request, fixture: Fixture) throws -> RecordedLocalPreparationAttempts {
        let initial = try #require(RecordedLocalPreparationAttempt(ordinal: 1, kind: .initial, observedAt: time))
        let failure = RecordedAPIAttempt(ordinal: 1, kind: .stream, startedAt: time.addingTimeInterval(1),
            finishedAt: time.addingTimeInterval(2), outcome: .failed, reports: [])
        let stopped = RecordedAPIAttempt(ordinal: 2, kind: .stream, startedAt: time.addingTimeInterval(2),
            finishedAt: time.addingTimeInterval(3), outcome: .interrupted, reports: [])
        let first = try #require(RecordedLocalPreparationAttempts([initial.recording([failure, stopped])]))
        var reply = Message(id: request.capture.assistantID, role: .assistant, content: "Initial partial statement",
                            isStreaming: true, recordedLocalPreparationAttempts: first)
        reply.finishInterrupted()
        try fixture.save(reply, chat: "A")
        let interrupted = try #require(try fixture.db.pointTaskDetails(scope: fixture.a,
            generation: fixture.generation, snapshot: request.capture))
        #expect(interrupted.preparations == first)
        #expect(interrupted.events.map { $0.kind } == [.request, .interrupted])
        let requestEvent = try #require(interrupted.events.first)

        reply.beginRetry(isStreaming: true)
        let retry = try #require(RecordedLocalPreparationAttempt(ordinal: 2, kind: .busyRetry,
                                                                 observedAt: time.addingTimeInterval(4)))
        let response = RecordedAPIAttempt(ordinal: 1, kind: .completion, startedAt: time.addingTimeInterval(5),
            finishedAt: time.addingTimeInterval(6), outcome: .response, reports: [])
        let updated = first.appending(retry.recording([response]))
        reply.recordedLocalPreparationAttempts = updated
        reply.content = "Retried statement"
        reply.isFinished = true
        reply.setStreaming(false)
        try fixture.save(reply, chat: "A")
        try fixture.save(reply, chat: "A")
        let restored = try #require(try fixture.db.pointTaskDetails(scope: fixture.a,
            generation: fixture.generation, snapshot: request.capture))
        #expect(restored.events.first == requestEvent)
        #expect(restored.events.map { $0.kind } == [.request, .interrupted, .statement])
        #expect(restored.preparations == updated && !reply.wasInterrupted)
        return updated
    }

    private func expectOwnedHistory(_ fixture: Fixture, first: Request, next: Request, foreign: Request,
                                    preparations: RecordedLocalPreparationAttempts,
                                    secondPreparations: RecordedLocalPreparationAttempts,
                                    observation: PointTaskEvent) throws {
        let details = try #require(try fixture.db.pointTaskDetails(scope: fixture.a, generation: fixture.generation,
                                                                   snapshot: first.capture))
        let separate = try #require(try fixture.db.pointTaskDetails(scope: fixture.a, generation: fixture.generation,
                                                                    snapshot: next.capture))
        let other = try #require(try fixture.db.pointTaskDetails(scope: fixture.b, generation: fixture.generation,
                                                                 snapshot: foreign.capture))
        #expect(details.preparations == preparations && separate.preparations == secondPreparations)
        #expect(other.preparations == nil && other.events.map { $0.kind } == [.request])
        #expect(details.events.allSatisfy { $0.requestID == first.capture.requestID })
        #expect(separate.events.map { $0.kind } == [.request, .statement])
        #expect(separate.events.allSatisfy { $0.requestID == next.capture.requestID })
        #expect(PointTaskReview.rows(details.events).map { $0.evidence } == [observation])
        #expect(PointTaskReview.rows(separate.events).isEmpty)
        let all = try #require(try fixture.db.pointEvents(scope: fixture.a, generation: fixture.generation))
        #expect(all.filter { $0.kind == .request }.map { $0.requestID } == [first.capture.requestID, next.capture.requestID])
        #expect(all.filter { $0.kind == .statement }.map { $0.sourceID } == [first.capture.assistantID, next.capture.assistantID])
        #expect(preparations.observations.map { $0.ordinal } == [1, 2])
        #expect(preparations.observations.map { ($0.apiAttempts ?? []).map { $0.ordinal } } == [[1, 2], [1]])
        #expect(try fixture.db.pointTaskDetails(scope: fixture.b, generation: fixture.generation,
                                                snapshot: first.capture) == nil)
        #expect(try fixture.db.pointTaskDetails(scope: fixture.a, generation: fixture.generation,
                                                snapshot: foreign.capture) == nil)
        let swapped = PointRequestSnapshot(requestID: first.capture.requestID, userID: first.capture.userID,
            assistantID: next.capture.assistantID, mode: first.capture.mode, recordedAt: first.capture.recordedAt,
            sessionID: "A", projectRoot: root, prompt: first.user.content, materials: [], sources: [], omitted: 0)
        #expect(try fixture.db.pointTaskDetails(scope: fixture.a, generation: fixture.generation,
                                                snapshot: swapped) == nil)
    }

    private func expectStoredModes(_ fixture: Fixture, first: Request, next: Request, plain: Message, legacy: Message) throws {
        let rows = fixture.bridge.loadMessages(sessionId: "A")
        #expect(rows.count == 6)
        let firstRow = try #require(rows.first { $0.id == first.capture.userID })
        let nextRow = try #require(rows.first { $0.id == next.capture.userID })
        let ordinary = try #require(rows.first { $0.id == plain.id })
        let historical = try #require(rows.first { $0.id == legacy.id })
        #expect(firstRow.sendInfo == first.user.sendInfo && nextRow.sendInfo == next.user.sendInfo)
        #expect(firstRow.sendInfo?.recordedContextCollection?.modeRaw == ContextMode.pointContext.rawValue)
        #expect(nextRow.sendInfo?.recordedContextCollection?.modeRaw == ContextMode.orchestrator.rawValue)
        #expect(firstRow.sendInfo?.recordedContextCollection?.enteredPointCollection == true)
        #expect(nextRow.sendInfo?.recordedContextCollection?.enteredPointCollection == false)
        #expect(ordinary.content == plain.content && ordinary.sendInfo == plain.sendInfo)
        #expect(ordinary.sendInfo?.recordedContextCollection?.modeRaw == ContextMode.normal.rawValue)
        #expect(ordinary.sendInfo?.pointRequest == nil && historical.sendInfo?.pointRequest == nil)
        #expect(historical.content == legacy.content && historical.sendInfo?.recordedContextCollection == nil)
        #expect(rows.filter { $0.id == first.capture.assistantID && $0.content == "Retried statement" }.count == 1)
    }

    private struct Fixture {
        let db: DatabaseManager
        let sql: Connection
        let bridge: DatabaseBridge
        let generation: DatabaseStartupReadReceipt
        let a: PassiveRecordedFileJournalScope
        let b: PassiveRecordedFileJournalScope

        init(root: String, scratch: URL) throws {
            let db = DatabaseManager.createInMemory()
            try #require(db.isInMemory && db.dbPath == ":memory:")
            self.db = db
            sql = try #require(db.db)
            generation = try #require(db.startupReadReceipt)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: scratch)
            try db.insertProject(id: root, name: "Synthetic", path: root)
            for chat in ["A", "B"] {
                try db.insertSession(id: chat, projectId: root, title: chat, directory: root)
            }
            a = try #require(PassiveRecordedFileJournalScope(sessionID: "A", projectRoot: root, workspaceRoot: root))
            b = try #require(PassiveRecordedFileJournalScope(sessionID: "B", projectRoot: root, workspaceRoot: root))
        }

        func save(_ message: Message, chat: String) throws {
            try #require(bridge.saveMessageReportingFailure(message, sessionId: chat))
        }
    }
}
