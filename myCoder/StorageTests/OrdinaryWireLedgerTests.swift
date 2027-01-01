import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Durable ordinary wire checkpoint ownership")
struct OrdinaryWireLedgerTests {
    private typealias Wire = OrdinaryWireHistory

    @Test("Same attempt CAS preserves observed result, rejects old revision and generic writer")
    func captureAndFence() throws {
        let f = try Fixture()
        let owner = f.wireOwner()
        let started = try f.checkpoint(owner, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        let native = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [.init(id: "call", name: "inspect", arguments: #"{"a":1}"#)],
            results: [], wireWasAppended: false)))
        _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .inFlight, events: [f.user, native])
        let observed = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [.init(id: "call", name: "inspect", arguments: #"{"a":1}"#)],
            results: [.init(callID: "call", kind: .observed, wireText: "")], wireWasAppended: false)))
        _ = try f.checkpoint(owner, previous: 1, revision: 2, state: .inFlight, events: [f.user, observed])
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .inFlight, events: [f.user, native])
        }
        let altered = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [.init(id: "call", name: "inspect", arguments: #"{"a":1}"#)],
            results: [.init(callID: "call", kind: .observed, wireText: "fabricated")], wireWasAppended: false)))
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(owner, previous: 2, revision: 3, state: .inFlight, events: [f.user, altered])
        }
        let message = Message(id: "assistant", role: .assistant, content: "Owner partial\0end",
            parts: [.toolCall(name: "inspect", args: "{}", result: "", callID: "call")], isFinished: false)
        #expect(f.bridge.saveOrdinaryWireMessage(message, owner: f.owner, attemptID: owner.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        let stale = Message(id: "assistant", role: .assistant, content: "Stale generic",
                            parts: [], isFinished: true)
        #expect(!f.bridge.saveMessageReportingFailure(stale, sessionId: f.owner.sessionID))
        #expect(!f.bridge.saveOrdinaryWireMessage(stale, owner: f.owner, attemptID: owner.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 1))
        #expect(!f.bridge.saveOrdinaryWireMessage(message, owner: f.owner, attemptID: owner.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        #expect(!f.bridge.saveOrdinaryWireMessage(stale, owner: f.owner, attemptID: UUID(),
                                                expectedStorage: f.storage, bodyRevision: 0))
        #expect(throws: SQLite.Result.self) { try f.sql.run("DELETE FROM message_parts WHERE message_id='assistant'") }
        #expect(throws: SQLite.Result.self) { try f.sql.run("UPDATE messages SET completion_tokens=999 WHERE id='assistant'") }
        #expect(throws: SQLite.Result.self) { try f.database.insertMessagePart(id:"unowned", messageId:"assistant", type:"text",
                                                                              content:"stale", sequenceOrder:0) }
        let snapshot = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                               includeOrdinaryWireLedger: true)
        #expect(snapshot.recordedTurns.count == 1 && snapshot.recordedTurns.first?.revision == 2)
        #expect(snapshot.entries.last?.record.content == "Owner partial\0end")
        #expect(snapshot.entries.last?.parts.first?.toolResult == "")
        guard let captured = snapshot.recordedTurns.first,
              case .native(let batch) = captured.turn.events[1].event else {
            Issue.record("Missing actual pending result"); return
        }
        #expect(!batch.wireWasAppended && batch.results.first?.wireText == "")
        #expect(try f.sql.scalar("SELECT count(*) FROM ordinary_wire_write_permit") as? Int64 == 0)
        // Other modes/chats get the existing generic save path, untouched.
        let other = Message(id: "other-assistant", role: .assistant, content: "Another ordinary app mode")
        #expect(f.bridge.saveMessageReportingFailure(other, sessionId: "other-chat"))
        _ = started
    }

    @Test("Fresh explicit retry proof archives previous attempt; stale body and ledger cannot reopen successor")
    func sameRowRetry() throws {
        let f = try Fixture()
        let first = f.wireOwner()
        _ = try f.checkpoint(first, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        _ = try f.checkpoint(first, previous: 0, revision: 1, state: .interrupted, events: [f.user])
        let final = Message(id: "assistant", role: .assistant, content: "Old partial", isFinished: true, wasInterrupted: true)
        #expect(f.bridge.saveOrdinaryWireMessage(final, owner: f.owner, attemptID: first.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        let successor = f.wireOwner()
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(successor, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        }
        let retry = try f.database.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: f.storage,
            currentUser: .init(sessionID: f.owner.sessionID, rowID: "human", content: .init("Prepared human request")),
            rawAuthoredText: "Authored", knownNotices: [], confirmedNoLiveAttempt: true)
        _ = try f.database.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: .init(owner: successor, state: .inFlight, events: [f.user]), owner: f.owner,
            expectedStorage: f.storage, authoredProof: retry.authoredProof, retrying: retry)
        let shell = Message(id: "assistant", role: .assistant, content: "", isFinished: false)
        #expect(f.bridge.saveOrdinaryWireMessage(shell, owner: f.owner, attemptID: successor.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        #expect(!f.bridge.saveOrdinaryWireMessage(final, owner: f.owner, attemptID: first.attemptID,
                                                 expectedStorage: f.storage, bodyRevision: 0))
        #expect(!f.bridge.saveMessageReportingFailure(final, sessionId: f.owner.sessionID))
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(first, previous: 1, revision: 2, state: .interrupted, events: [f.user])
        }
        let snapshot = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                               includeOrdinaryWireLedger: true)
        #expect(snapshot.recordedTurns.map(\.isCurrent) == [false, true])
        #expect(snapshot.recordedTurns.map { $0.turn.owner.attemptID } == [first.attemptID, successor.attemptID])
        #expect(snapshot.recordedTurns.first?.retiredPresentation?.body == "Old partial")
        #expect(snapshot.recordedTurns.last?.retiredPresentation == nil)
        #expect(snapshot.entries.last?.record.content == "" && snapshot.entries.last?.record.isFinished == false)
    }

    @Test("Same current epoch cannot be recovered as an abandoned old process; deleting source removes ledger")
    func recoveryAndDeleteFence() throws {
        let f = try Fixture()
        let owner = f.wireOwner()
        _ = try f.checkpoint(owner, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        #expect(throws: OrdinaryWireLedgerError.requiresConfirmedRecovery) {
            _ = try f.database.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                attemptID: owner.attemptID, expectedRevision: 0, expectedStorage: f.storage, confirmedNoLiveAttempt: false)
        }
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.database.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                attemptID: owner.attemptID, expectedRevision: 0, expectedStorage: f.storage, confirmedNoLiveAttempt: true)
        }
        try f.database.deleteMessage(id: "assistant")
        #expect(try f.sql.scalar("SELECT count(*) FROM ordinary_wire_ledger") as? Int64 == 0)
        try f.database.insertMessage(id: "assistant", sessionId: f.owner.sessionID, role: "assistant", content: "", isFinished: false)
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .interrupted, events: [f.user])
        }
    }

    @Test("Initial claim cannot bypass another current unsettled attempt in the same chat")
    func oneCurrentInFlightPerChat() throws {
        let f = try Fixture()
        let old = f.wireOwner()
        _ = try f.checkpoint(old, previous: nil, revision: 0, state: .inFlight, events: [f.user])

        // A direct storage caller can supply a valid newest human/shell proof.
        // Deliberately bypass any UI/sender admission guard.
        func fresh(_ scope: OrdinaryStoredHistoryOwner, suffix: String) throws
            -> (turn: Wire.Turn, proof: OrdinaryWireAuthoredProof) {
            let user = "fresh-human-" + suffix
            let assistant = "fresh-assistant-" + suffix
            try f.database.insertMessage(id: user, sessionId: scope.sessionID, role: "user", content: "Fresh")
            try f.database.insertMessage(id: assistant, sessionId: scope.sessionID, role: "assistant", content: "", isFinished: false)
            let snapshot = try f.database.readOrdinaryStoredHistory(owner: scope, expectedStorage: f.storage)
            let current = Wire.CurrentUser(sessionID: scope.sessionID, rowID: user, content: .init("Prepared fresh"))
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: scope,
                expectedStorage: f.storage, currentUser: current,
                boundary: .persistedCurrentTurn(rawAuthoredText: "Fresh", assistantID: assistant,
                    assistantPlaceholderBody: "", knownNotices: []))
            let proof = try #require(prepared.currentAuthoredProof)
            let identity = Wire.Owner(sessionID: scope.sessionID, userID: user, assistantID: assistant, attemptID: UUID())
            let event = Wire.StampedEvent(ordinal: 0, event: .user(current.content))
            return (.init(owner: identity, state: .inFlight, events: [event]), proof)
        }

        let next = try fresh(f.owner, suffix: "a")
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.database.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
                turn: next.turn, owner: f.owner, expectedStorage: f.storage, authoredProof: next.proof)
        }
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 1)

        let other = OrdinaryStoredHistoryOwner(sessionID: "other-chat",
            storedProjectID: f.owner.storedProjectID, storedDirectory: f.owner.storedDirectory)
        let independent = try fresh(other, suffix: "b")
        _ = try f.database.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: independent.turn, owner: other, expectedStorage: f.storage, authoredProof: independent.proof)
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger WHERE state='inFlight'") as? Int64 == 2)

        // The earlier admitted turn may finish its exact CAS even with a
        // later shell already stored. After that terminal receipt the new
        // same-chat claim can proceed; the other chat remains independent.
        _ = try f.checkpoint(old, previous: 0, revision: 1, state: .interrupted, events: [f.user])
        _ = try f.database.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: next.turn, owner: f.owner, expectedStorage: f.storage, authoredProof: next.proof)
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger WHERE session_id=? AND state='inFlight'",
                                 f.owner.sessionID) as? Int64 == 1)
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger WHERE state='inFlight'") as? Int64 == 2)
        #expect(try f.sql.scalar("SELECT COUNT(*) FROM ordinary_wire_ledger") as? Int64 == 3)
    }

    @Test("Edited authored history exposes exact rejected state without replay authority", arguments: [false, true])
    func changedAuthoredInput(terminal: Bool) throws {
        let f = try Fixture()
        let owner = f.wireOwner()
        _ = try f.checkpoint(owner, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        if terminal {
            let final = Wire.StampedEvent(ordinal: 1, event: .assistant(.init("Historical response")))
            _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .inFlight, events: [f.user, final])
            _ = try f.checkpoint(owner, previous: 1, revision: 2, state: .completed, events: [f.user, final])
            #expect(f.bridge.saveOrdinaryWireMessage(.init(id: "assistant", role: .assistant, content: "Historical response",
                isFinished: true), owner: f.owner, attemptID: owner.attemptID, expectedStorage: f.storage, bodyRevision: 0))
        }
        try f.database.insertMessage(id: "human", sessionId: f.owner.sessionID, role: "user", content: "Edited")
        if !terminal {
            #expect(throws: OrdinaryWireLedgerError.invalidOwner) {
                _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .interrupted, events: [f.user])
            }
        }
        let snapshot = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                                 includeOrdinaryWireLedger: true)
        #expect(snapshot.recordedTurns.isEmpty && snapshot.rejectedRecordedTurns.count == 1)
        let rejected = try #require(snapshot.rejectedRecordedTurns.first)
        #expect(rejected.isCurrent && rejected.attemptID == owner.attemptID && rejected.assistantID == "assistant")
        #expect(rejected.state == (terminal ? .completed : .inFlight))
        #expect(snapshot.entries.first?.record.content == "Edited")
        // The stored rejection isn't a replay; even legitimate edited terminal
        // history stays visible as raw rows and an explicit unavailable note.
        let next = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: f.owner,
            expectedStorage: f.storage, currentUser: .init(sessionID: f.owner.sessionID, rowID: "next",
                content: .init("Continue")), boundary: .beforeUserAppend)
        #expect(next.prior.count == 2 && next.rejectedRecordedAttempts.count == 1)
        guard let item = next.prior.last, case .historical(let raw) = item else {
            Issue.record("Rejected typed evidence must not replace its historical row")
            return
        }
        #expect(raw.pieces.contains(where: {
            if case .storedNote(let note) = $0 { return note.kind == .unavailableWireAttempt }
            return false
        }))
    }

    @Test("Private file reopen recovers a confirmed abandoned epoch and preserves pending result evidence")
    func reopenedRecovery() throws {
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("ordinary-ledger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("synthetic.sqlite")
        let f = try Fixture(database: DatabaseManager(preparingAt: url))
        let first = f.wireOwner()
        _ = try f.checkpoint(first, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        let pending = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [.init(id: "observed", name: "inspect", arguments: "{}"),
                    .init(id: "unknown", name: "inspect", arguments: "{}")],
            results: [.init(callID: "observed", kind: .observed, wireText: "")], wireWasAppended: false)))
        _ = try f.checkpoint(first, previous: 0, revision: 1, state: .inFlight, events: [f.user, pending])
        let partial = Message(id: "assistant", role: .assistant, content: "Prior partial", isFinished: false)
        #expect(f.bridge.saveOrdinaryWireMessage(partial, owner: f.owner, attemptID: first.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        f.database.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        let generation = try #require(reopened.startupReadReceipt)
        let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
        #expect(stamp != f.storage)
        let original = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: stamp,
                                                               includeOrdinaryWireLedger: true)
        #expect(original.recordedTurns.first?.turn.state == .inFlight && original.entries.last?.record.isFinished == false)
        _ = try reopened.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
            attemptID: first.attemptID, expectedRevision: 1, expectedStorage: stamp, confirmedNoLiveAttempt: true)
        let recovered = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: stamp,
                                                                includeOrdinaryWireLedger: true)
        #expect(recovered.recordedTurns.first?.turn.state == .interrupted)
        #expect(recovered.recordedTurns.first?.revision == 2)
        let recoveredTurn = try #require(recovered.recordedTurns.first?.turn)
        guard let finalCapture = recoveredTurn.events.last, case .native(let evidence) = finalCapture.event else {
            Issue.record("Missing observed empty result"); return
        }
        #expect(!evidence.wireWasAppended && evidence.calls.count == 2)
        #expect(evidence.results.count == 1 && evidence.results[0].wireText == "")
        #expect(evidence.results[0].callID == "observed" && evidence.results[0].kind == .observed)
        #expect(recovered.entries.last?.record.content == "Prior partial")
        #expect(recovered.entries.last?.record.isFinished == true)
        #expect(recovered.entries.last?.record.metadata?.contains("wasInterrupted") == true)
        let next = try OrdinaryStoredHistoryProjection.prepare(snapshot: recovered, owner: f.owner,
            expectedStorage: stamp, currentUser: .init(sessionID: f.owner.sessionID,
                rowID: "next-user", content: .init("Continue")), boundary: .beforeUserAppend)
        #expect(next.prior.count == 2)
        guard let last = next.prior.last, case .historical(let historical) = last else {
            Issue.record("Recovered partial must not disappear in native replay"); return
        }
        #expect(historical.wasInterrupted)
        #expect(historical.pieces.compactMap { piece -> String? in
            if case .content(let content) = piece { return content.text }; return nil
        } == ["Prior partial"])
        #expect(historical.pieces.contains { piece in
            if case .storedNote(let note) = piece { return note.kind == .archivedWireAttempt }; return false
        })
        #expect(try reopened.deleteSession(id: f.owner.sessionID))
        let connection = try #require(reopened.db)
        #expect(try connection.scalar("SELECT count(*) FROM ordinary_wire_ledger") as? Int64 == 0)
    }

    @Test("A terminal wire checkpoint survives reopening before the final presentation commit")
    func reopenedTerminalPresentation() throws {
        for state in [Wire.TurnState.completed, .failed, .interrupted] {
            let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("ordinary-ledger-terminal-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(at: root) }
            let url = root.appendingPathComponent("synthetic.sqlite")
            let f = try Fixture(database: DatabaseManager(preparingAt: url))
            let attempt = f.wireOwner()
            _ = try f.checkpoint(attempt, previous: nil, revision: 0, state: .inFlight, events: [f.user])
            let partial = Message(id: "assistant", role: .assistant, content: "Visible \0partial",
                                  parts: [.text("Visible \0partial")], isFinished: false)
            #expect(f.bridge.saveOrdinaryWireMessage(partial, owner: f.owner, attemptID: attempt.attemptID,
                                                    expectedStorage: f.storage, bodyRevision: 0))
            let captured = Wire.StampedEvent(ordinal: 1, event: .assistant(.init("Exact wire final")))
            let events = [f.user, captured]
            _ = try f.checkpoint(attempt, previous: 0, revision: 1, state: .inFlight, events: events)
            _ = try f.checkpoint(attempt, previous: 1, revision: 2, state: state, events: events)
            // The still-live connection may not self-adopt its own unfinished display.
            #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
                _ = try f.database.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                    attemptID: attempt.attemptID, expectedRevision: 2, expectedStorage: f.storage, confirmedNoLiveAttempt: true)
            }
            let before = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                                  includeOrdinaryWireLedger: true)
            #expect(before.entries.last?.record.isFinished == false)
            let originalTurn = try #require(before.recordedTurns.first?.turn)
            f.database.disconnectForReset()
            let reopened = DatabaseManager(preparingAt: url)
            let generation = try #require(reopened.startupReadReceipt)
            let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
            #expect(throws: OrdinaryWireLedgerError.requiresConfirmedRecovery) {
                _ = try reopened.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                    attemptID: attempt.attemptID, expectedRevision: 2, expectedStorage: stamp, confirmedNoLiveAttempt: false)
            }
            _ = try reopened.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                attemptID: attempt.attemptID, expectedRevision: 2, expectedStorage: stamp, confirmedNoLiveAttempt: true)
            let after = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: stamp,
                                                               includeOrdinaryWireLedger: true)
            let preserved = try #require(after.recordedTurns.first)
            #expect(preserved.turn.state == state && preserved.revision == 3 && preserved.bodyRevision == 0)
            #expect(try OrdinaryWireLedgerCodec.equal(preserved.turn, originalTurn))
            #expect(after.entries.last?.record.content == "Visible \0partial")
            #expect(after.entries.last?.parts.first?.content == "Visible \0partial")
            #expect(after.entries.last?.record.isFinished == true)
            #expect(after.entries.last?.record.metadata?.contains("wasInterrupted") == true)
            #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
                _ = try reopened.recoverAbandonedOrdinaryWireHistory(owner: f.owner, assistantID: "assistant",
                    attemptID: attempt.attemptID, expectedRevision: 3, expectedStorage: stamp, confirmedNoLiveAttempt: true)
            }
            let next = try OrdinaryStoredHistoryProjection.prepare(snapshot: after, owner: f.owner,
                expectedStorage: stamp, currentUser: .init(sessionID: f.owner.sessionID,
                    rowID: "new-user", content: .init("Continue")), boundary: .beforeUserAppend)
            #expect(next.prior.count == 2)
            guard let item = next.prior.last, case .historical(let row) = item else {
                Issue.record("Terminal capture with damaged display must preserve raw chronology"); continue
            }
            #expect(row.wasInterrupted)
            #expect(row.pieces.contains { piece in
                if case .content(let content) = piece { return content.text == "Visible \0partial" }; return false
            })
        }
    }

    @Test("Completed replay requires unchanged terminal typed body and preserves unmatched raw detail")
    func completedReplay() throws {
        for (body, parts, expectsRecorded) in [
            ("Final", [MessagePartContent.text("Final")], true),
            ("Unmatched body", [MessagePartContent.text("Unmatched body")], false),
            ("Final", [MessagePartContent.text("Unmatched timeline")], false)
        ] {
            let f = try Fixture()
            let owner = f.wireOwner()
            let final = Wire.StampedEvent(ordinal: 1, event: .assistant(.init("Final")))
            _ = try f.checkpoint(owner, previous: nil, revision: 0, state: .inFlight, events: [f.user])
            _ = try f.checkpoint(owner, previous: 0, revision: 1, state: .inFlight, events: [f.user, final])
            _ = try f.checkpoint(owner, previous: 1, revision: 2, state: .completed, events: [f.user, final])
            #expect(f.bridge.saveOrdinaryWireMessage(
                Message(id: "assistant", role: .assistant, content: body, parts: parts, isFinished: true),
                owner: f.owner, attemptID: owner.attemptID, expectedStorage: f.storage, bodyRevision: 0))
            let saved = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                                includeOrdinaryWireLedger: true)
            let next = try OrdinaryStoredHistoryProjection.prepare(snapshot: saved, owner: f.owner,
                expectedStorage: f.storage, currentUser: .init(sessionID: f.owner.sessionID,
                    rowID: "next-user", content: .init("Continue")), boundary: .beforeUserAppend)
            if expectsRecorded {
                #expect(next.prior.count == 1)
                guard let first = next.prior.first, case .recorded(let turn) = first else {
                    Issue.record("Exact terminal match was not replayed"); continue
                }
                #expect(turn.owner.attemptID == owner.attemptID)
            } else {
                #expect(next.prior.count == 2)
                guard let last = next.prior.last, case .historical(let row) = last else {
                    Issue.record("Unmatched original row was lost"); continue
                }
                #expect(row.pieces.contains { piece in
                    switch piece {
                    case .content(let content): content.text == body
                    case .storedNote(let note): note.kind == .unplacedRowBody && note.text == body
                    default: false
                    }
                })
                #expect(row.pieces.contains { piece in
                    if case .storedNote(let note) = piece { return note.kind == .archivedWireAttempt }; return false
                })
            }
        }
    }

    @Test("Restarted explicit retry binds original authored bytes, archives exact old part results, resets atomically")
    func retryAfterReopen() throws {
        let root = TestDatabaseScratch.runnerRoot.appendingPathComponent("ordinary-retry-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("fixture.sqlite")
        let f = try Fixture(database: DatabaseManager(preparingAt: url))
        let first = f.wireOwner()
        _ = try f.checkpoint(first, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        _ = try f.checkpoint(first, previous: 0, revision: 1, state: .interrupted, events: [f.user])
        let previous = Message(id: "assistant", role: .assistant, content: "Old\0answer",
            parts: [.toolCall(name: "old", args: "{}", result: "", callID: "known"),
                    .toolCall(name: "old", args: "{}", result: nil, callID: "unknown")],
            isFinished: true, wasInterrupted: true)
        #expect(f.bridge.saveOrdinaryWireMessage(previous, owner: f.owner, attemptID: first.attemptID,
                                                expectedStorage: f.storage, bodyRevision: 0))
        let newUser = Wire.CurrentUser(sessionID: f.owner.sessionID, rowID: "human", content: .init("Prepared again"))
        let stale = try f.database.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: f.storage,
            currentUser: newUser, rawAuthoredText: "Authored", knownNotices: [], confirmedNoLiveAttempt: true)
        f.database.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        let reopenedGeneration = try #require(reopened.startupReadReceipt)
        let stamp = try #require(reopened.localCommandStorageStamp(expectedGeneration: reopenedGeneration))
        let successor = f.wireOwner(), newEvent = Wire.StampedEvent(ordinal: 0, event: .user(newUser.content))
        let newTurn = Wire.Turn(owner: successor, state: .inFlight, events: [newEvent])
        #expect(throws: OrdinaryWireLedgerError.invalidOwner) {
            _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0, turn: newTurn,
                owner: f.owner, expectedStorage: stamp, authoredProof: stale.authoredProof, retrying: stale)
        }
        #expect(throws: OrdinaryWireLedgerError.requiresConfirmedRecovery) {
            _ = try reopened.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
                priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: stamp,
                currentUser: newUser, rawAuthoredText: "Authored", knownNotices: [], confirmedNoLiveAttempt: false)
        }
        #expect(throws: OrdinaryWireLedgerError.invalidOwner) {
            _ = try reopened.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
                priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: stamp,
                currentUser: newUser, rawAuthoredText: "Edited", knownNotices: [], confirmedNoLiveAttempt: true)
        }
        let fresh = try reopened.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: stamp,
            currentUser: newUser, rawAuthoredText: "Authored", knownNotices: [], confirmedNoLiveAttempt: true)
        let wrongProof = try reopened.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: first.attemptID, expectedRevision: 1, expectedBodyRevision: 0, expectedStorage: stamp,
            currentUser: .init(sessionID: f.owner.sessionID, rowID: "human", content: .init("Other prepared input")),
            rawAuthoredText: "Authored", knownNotices: [], confirmedNoLiveAttempt: true)
        #expect(!fresh.matchesAuthored(wrongProof.authoredProof))
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            let different = Wire.StampedEvent(ordinal: 0, event: .user(.init("Other prepared input")))
            _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
                turn: .init(owner: successor, state: .inFlight, events: [different]), owner: f.owner,
                expectedStorage: stamp, authoredProof: wrongProof.authoredProof, retrying: fresh)
        }
        _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0, turn: newTurn,
            owner: f.owner, expectedStorage: stamp, authoredProof: fresh.authoredProof, retrying: fresh)
        let after = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        #expect(after.recordedTurns.count == 2)
        let retired = try #require(after.recordedTurns.first?.retiredPresentation)
        #expect(retired.body == "Old\0answer")
        #expect(retired.parts.count == 2 && retired.parts[0].toolResult == "" && retired.parts[1].toolResult == nil)
        #expect(after.entries.last?.record.content == "" && after.entries.last?.record.isFinished == false)
        #expect(after.entries.last?.parts.isEmpty == true)
        let projected = try OrdinaryStoredHistoryProjection.prepare(snapshot: after, owner: f.owner,
            expectedStorage: stamp, currentUser: .init(sessionID: f.owner.sessionID, rowID: "future", content: .init("Future")),
            boundary: .beforeUserAppend)
        guard let last = projected.prior.last, case .historical(let archive) = last else {
            Issue.record("Prior raw evidence disappeared during retry"); return
        }
        let note = try #require(archive.pieces.compactMap { piece -> String? in
            if case .storedNote(let note) = piece, note.kind == .archivedWireAttempt { return note.text }; return nil
        }.first)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(note.utf8)) as? [String: Any])
        #expect(json["retiredBody"] as? String == "Old\0answer")
        #expect(json["retiredDialogueParts"] as? [[String: Any]] != nil)
        #expect(json["reasoning"] == nil && json["metadata"] == nil)
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try reopened.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0, turn: newTurn,
                owner: f.owner, expectedStorage: stamp, authoredProof: fresh.authoredProof, retrying: fresh)
        }
    }

    @Test("A new or changed persisted suffix invalidates the preprepared initial claim")
    func changedInitialSuffix() throws {
        let f = try Fixture()
        let attempt = f.wireOwner()
        try f.database.insertMessage(id: "late-notice", sessionId: f.owner.sessionID,
                                     role: "system", content: "Unprepared notice")
        #expect(throws: OrdinaryWireLedgerError.invalidOwner) {
            _ = try f.checkpoint(attempt, previous: nil, revision: 0, state: .inFlight, events: [f.user])
        }
        #expect(try f.sql.scalar("SELECT count(*) FROM ordinary_wire_ledger") as? Int64 == 0)
    }

    private struct Fixture {
        let database: DatabaseManager
        let sql: Connection
        let bridge: DatabaseBridge
        let storage: LocalCommandStorageStamp
        let proof: OrdinaryWireAuthoredProof
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: "fixture", storedDirectory: "/fixture")
        let user = Wire.StampedEvent(ordinal: 0, event: .user(.init("Prepared human request")))

        init(database db: DatabaseManager = DatabaseManager.createInMemory()) throws {
            database = db
            sql = try #require(db.db)
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
            let generation = try #require(db.startupReadReceipt)
            storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
            for id in [owner.sessionID, "other-chat"] {
                try db.insertSession(id: id, projectId: owner.storedProjectID, title: id, directory: owner.storedDirectory)
            }
            try db.insertMessage(id: "human", sessionId: owner.sessionID, role: "user", content: "Authored")
            try db.insertMessage(id: "assistant", sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
            let snapshot = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: owner,
                expectedStorage: storage, currentUser: .init(sessionID: owner.sessionID, rowID: "human",
                    content: .init("Prepared human request")),
                boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: "assistant",
                    assistantPlaceholderBody: "", knownNotices: []))
            proof = try #require(prepared.currentAuthoredProof)
        }

        func wireOwner() -> Wire.Owner {
            .init(sessionID: owner.sessionID, userID: "human", assistantID: "assistant", attemptID: UUID())
        }

        func checkpoint(_ attempt: Wire.Owner, previous: Int?, revision: Int, state: Wire.TurnState,
                        events: [Wire.StampedEvent]) throws -> OrdinaryWireLedgerToken {
            try database.checkpointOrdinaryWireHistory(previousRevision: previous, revision: revision,
                turn: .init(owner: attempt, state: state, events: events), owner: owner,
                expectedStorage: storage, authoredProof: proof)
        }
    }
}
