import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage

@MainActor
@Suite("Saved queued human is committed before acknowledgement and feed publication")
struct QueuedHumanCommitReceiptTests {
    @MainActor private struct Fixture {
        let db: DatabaseManager
        let bridge: DatabaseBridge
        let store: MessageStore
        let phases = TurnPhaseCenter()
        let session = "queue-chat"
        let directory = "/synthetic/queue"
        let foreignSession = "foreign-chat"

        init() throws {
            let db = DatabaseManager.createInMemory()
            self.db = db
            try db.insertProject(id: directory, name: "Synthetic", path: directory)
            try db.insertSession(id: session, projectId: directory, title: "Queue", directory: directory)
            try db.insertSession(id: foreignSession, projectId: directory, title: "Foreign", directory: directory)
            try db.insertMessage(id: "foreign-prior", sessionId: foreignSession, role: "user", content: "Foreign prior")
            let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
            self.bridge = bridge
            let store = MessageStore(bridge: bridge, historyTurnPhases: phases, initialRenderAppearance: (.black, true))
            self.store = store
            store.currentSessionID = session
        }

        func scope() throws -> OrdinaryStoredHistoryScope {
            let generation = try #require(db.startupReadReceipt)
            return try db.readOrdinaryHistoryScope(sessionID: session, expectedDirectory: directory,
                                                    expectedGeneration: generation)
        }

        func rowCount(_ id: String) throws -> Int64 {
            let sql = try #require(db.db)
            let n = try sql.scalar("SELECT COUNT(*) FROM main.messages WHERE id=? COLLATE BINARY", id) as? Int64
            return try #require(n)
        }
    }

    @Test("Actual failed part insert rolls back human and retains the same queued item; success ACK sees committed row before feed")
    func queueRetainedOnSQLFailure() throws {
        let f = try Fixture()
        let sql = try #require(f.db.db)
        let queue = MessageQueue()
        let text = "Exact synthetic human"
        let message = Message(id: "queued-user", role: .user, content: text,
            parts: [.text(text), .image(base64: "YQ==", mimeType: "image/png")])
        let start = TurnTimeline.QueueStart(now: Date(timeIntervalSince1970: 100))
        let later = Date(timeIntervalSince1970: 145)
        queue.enqueue(text: text, type: .build, sessionID: f.session, queuedSince: start)
        let item = try #require(queue.pendingMessages.first)
        let originalTiming = TurnTimeline(queuedSince: item.queuedSince, now: { later }).summary(completed: true)
        #expect(originalTiming != nil)
        try sql.execute("""
            CREATE TRIGGER synthetic_part_refusal BEFORE INSERT ON message_parts
            WHEN NEW.message_id='queued-user' BEGIN SELECT RAISE(ABORT,'synthetic refusal'); END;
            """)
        var scope = try f.scope()
        var observedClaim: MessageQueue.ProcessingClaim?
        var outcomes: [QueuedUserAppendOutcome] = []
        var acknowledgements = 0
        queue.setOnProcess(waitsForAdmission: true) { current in
            guard let claim = queue.processingClaim(for: current.id) else {
                Issue.record("Missing queue claim")
                return
            }
            observedClaim = claim
            outcomes.append(f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: {
                queue.processingClaim(for: current.id) == claim
                    && queue.pendingMessages.contains { $0.id == current.id }
            }, acknowledge: {
                acknowledgements += 1
                #expect((try? f.rowCount(message.id)) == 1)
                #expect(f.store.messages(in: f.session).allSatisfy { $0.id != message.id })
                return queue.acknowledgeProcessing(claim)
            }))
        }
        queue.processNext()
        let firstClaim = try #require(observedClaim)
        #expect(outcomes == [.notCommitted])
        #expect(acknowledgements == 0)
        #expect(queue.pendingMessages.map(\.id) == [item.id])
        let retainedItem = try #require(queue.pendingMessages.first)
        #expect(TurnTimeline(queuedSince: retainedItem.queuedSince, now: { later }).summary(completed: true) == originalTiming)
        #expect(retainedItem.text == item.text)
        #expect(f.store.messages(in: f.session).isEmpty)
        #expect(try f.rowCount(message.id) == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM message_parts WHERE message_id=?", message.id) as? Int64 == 0)
        #expect(try f.rowCount("foreign-prior") == 1)
        #expect(!queue.finishProcessing(firstClaim))

        try sql.execute("DROP TRIGGER synthetic_part_refusal")
        scope = try f.scope()
        queue.processNext()
        let secondClaim = try #require(observedClaim)
        #expect(secondClaim != firstClaim)
        #expect(!queue.acknowledgeProcessing(firstClaim))
        #expect(outcomes == [.notCommitted, .committedAndAcknowledged])
        #expect(acknowledgements == 1)
        #expect(queue.pendingMessages.isEmpty)
        #expect(f.store.messages(in: f.session).map(\.id) == [message.id])
        let snapshot = try f.bridge.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage)
        #expect(snapshot.entries.map(\.record.id) == [message.id])
        #expect(snapshot.entries.first?.parts.map(\.type) == ["text", "image"])
        #expect(snapshot.entries.first?.parts.map(\.content) == [text, "image/png|YQ=="])
        #expect(queue.finishProcessing(secondClaim))
    }

    @Test("Withdrawn claim, changed schema and globally colliding row cannot append, ACK or overwrite")
    func staleClaimStorageAndCollision() throws {
        let f = try Fixture()
        let scope = try f.scope()
        let sql = try #require(f.db.db)
        var acknowledgements = 0
        let message = Message(id: "fresh", role: .user, content: "Fresh", parts: [.text("Fresh")])
        let denied = f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: { false },
            acknowledge: { acknowledgements += 1; return true })
        #expect(denied == .notCommitted)
        #expect(try f.rowCount("fresh") == 0)
        try sql.execute("CREATE TABLE synthetic_queue_stamp_change(id INTEGER)")
        let stale = f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: { true },
            acknowledge: { acknowledgements += 1; return true })
        #expect(stale == .notCommitted)
        #expect(try f.rowCount("fresh") == 0)
        let renewed = try f.scope()
        let colliding = Message(id: "foreign-prior", role: .user, content: "Wrong", parts: [.text("Wrong")])
        let collision = f.store.appendQueuedUserAfterCommit(colliding, scope: renewed, isClaimCurrent: { true },
            acknowledge: { acknowledgements += 1; return true })
        #expect(collision == .notCommitted)
        #expect(acknowledgements == 0)
        #expect(f.store.messages(in: f.session).isEmpty)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='foreign-prior'") as? String == "Foreign prior")
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 1)
    }

    @Test("Re-read committed initial owner and content metadata: a changed SQL row rolls back before queue ACK",
          arguments: ["owner", "role", "streaming", "finished", "metadata", "reasoning", "usage"])
    func changedInitialRowCannotAcknowledge(field: String) throws {
        let f = try Fixture()
        let sql = try #require(f.db.db)
        let update: String
        switch field {
        case "owner": update = "session_id='foreign-chat'"
        case "role": update = "role='assistant'"
        case "streaming": update = "is_streaming=1"
        case "finished": update = "is_finished=1"
        case "metadata": update = #"metadata='{"wasInterrupted":true}'"#
        case "reasoning": update = "reasoning='unexpected synthetic reasoning'"
        default: update = "model_id='unexpected-model',prompt_tokens=1"
        }
        // A local fixture only. The trigger mutates one new test row after
        // INSERT; take the scope after installing it so the schema cookie is
        // not the reason this observation is denied.
        try sql.execute("""
            CREATE TRIGGER synthetic_changed_queue_row AFTER INSERT ON messages
            WHEN NEW.id='queued-mutated' BEGIN
              UPDATE messages SET \(update) WHERE id=NEW.id;
            END;
            """)
        var scope = try f.scope()
        let raw = "Exact new authored text"
        let info = MessageSendInfo(parameters: .init(maxTokens: 100), modelID: "fixture-model",
            providerID: "fixture-provider", tools: [], sentAt: Date(timeIntervalSince1970: 42))
        let message = Message(id: "queued-mutated", role: .user, content: raw, parts: [.text(raw)], sendInfo: info)
        let queue = MessageQueue()
        queue.enqueue(text: raw, type: .build, sessionID: f.session)
        let item = try #require(queue.pendingMessages.first)
        var outcome: QueuedUserAppendOutcome?
        var claim: MessageQueue.ProcessingClaim?
        var acknowledgements = 0
        queue.setOnProcess(waitsForAdmission: true) { current in
            guard let active = queue.processingClaim(for: current.id) else { return }
            claim = active
            outcome = f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: {
                queue.canAcknowledgeProcessing(active)
            }, acknowledge: {
                acknowledgements += 1
                return queue.acknowledgeProcessing(active)
            })
        }
        queue.processNext()
        #expect(outcome == .notCommitted && acknowledgements == 0)
        #expect(try f.rowCount(message.id) == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM message_parts WHERE message_id=?", message.id) as? Int64 == 0)
        #expect(try sql.scalar("SELECT COUNT(*) FROM messages") as? Int64 == 1)
        #expect(try sql.scalar("SELECT content FROM messages WHERE id='foreign-prior'") as? String == "Foreign prior")
        #expect(f.store.messages(in: f.session).isEmpty && queue.pendingMessages.map(\.id) == [item.id])
        let captured = try #require(claim)
        #expect(!queue.finishProcessing(captured))

        try sql.execute("DROP TRIGGER synthetic_changed_queue_row")
        scope = try f.scope()
        queue.processNext()
        let newClaim = try #require(claim)
        #expect(newClaim != captured)
        #expect(outcome == .committedAndAcknowledged && acknowledgements == 1)
        #expect(queue.pendingMessages.isEmpty && queue.finishProcessing(newClaim))
        let saved = try f.bridge.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage)
        let entry = try #require(saved.entries.first)
        #expect(entry.record.id == message.id && entry.record.sessionId == f.session && entry.record.role == "user")
        #expect(entry.record.content == raw && !entry.record.isFinished && entry.record.reasoning == nil)
        #expect(MessageMetadataCodec.decode(entry.record.metadata).sendInfo == info)
        #expect(entry.record.modelId == nil && entry.record.providerId == nil && entry.record.promptTokens == nil)
    }

    @Test("A truly persisted unresolved ordinary predecessor atomically blocks a new queued human")
    func unsettledLedgerBlocksQueueCommit() async throws {
        let f = try Fixture()
        let prior = Message(id: "prior-u", role: .user, content: "Prior", parts: [.text("Prior")])
        f.store.append(prior, to: f.session)
        let turn = f.phases.begin(sessionID: f.session, assistantID: "prior-a")
        f.store.append(.init(id: "prior-a", role: .assistant, content: "", isStreaming: true), to: f.session)
        let prepared = try await OrdinaryDirectHistorySendService.prepare(
            .init(userID: prior.id, directory: f.directory, rawAuthoredText: prior.content, knownNotices: []),
            turn: turn, modelText: prior.content, directParts: [], system: "Synthetic", dialect: .native,
            bridge: f.bridge, store: f.store, phases: f.phases)
        try await prepared.capture.start(prepared.messages.last)
        f.store.unbindOrdinaryWirePresentation(prepared.binding)
        let scope = try f.scope()
        #expect(try f.bridge.hasUnsettledOrdinaryWireAttempt(owner: scope.owner, expectedStorage: scope.storage))
        let fresh = Message(id: "held-fresh", role: .user, content: "Held", parts: [.text("Held")])
        let denied = f.store.appendQueuedUserAfterCommit(fresh, scope: scope, isClaimCurrent: { true },
            acknowledge: { Issue.record("Unresolved prior admitted new queue"); return true })
        #expect(denied == .notCommitted)
        #expect(try f.rowCount(fresh.id) == 0)
        let snapshot = try f.bridge.readOrdinaryStoredHistory(owner: scope.owner,
            expectedStorage: scope.storage, includeOrdinaryWireLedger: true)
        #expect(snapshot.entries.map(\.record.id) == [prior.id, "prior-a"])
        #expect(snapshot.recordedTurns.first?.turn.state == .inFlight)
    }

    @Test("Committed but unacknowledged remains explicit held row with exact raw bytes, never a second save")
    func committedWithoutAck() throws {
        let f = try Fixture()
        let scope = try f.scope()
        let body = "Synthetic\0exact e\u{0301}"
        let message = Message(id: "committed-held", role: .user, content: body, parts: [.text(body)])
        let outcome = f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: { true },
            acknowledge: { false })
        #expect(outcome == .committedWithoutAcknowledgement)
        #expect(f.store.messages(in: f.session).map(\.id) == [message.id])
        let saved = try f.bridge.readOrdinaryStoredHistory(owner: scope.owner, expectedStorage: scope.storage)
        let raw = try #require(saved.entries.first)
        #expect(Data(raw.record.content.utf8) == Data(body.utf8))
        #expect(raw.parts.first?.content.map { Data($0.utf8) } == Data(body.utf8))
        #expect(try f.rowCount(message.id) == 1)
        let retry = f.store.appendQueuedUserAfterCommit(message, scope: scope, isClaimCurrent: { true },
            acknowledge: { Issue.record("Duplicate committed row acknowledged"); return true })
        #expect(retry == .notCommitted)
        #expect(try f.rowCount(message.id) == 1)
    }
}
