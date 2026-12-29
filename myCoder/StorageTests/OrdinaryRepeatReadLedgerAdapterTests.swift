import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Ordinary repeat physical anchor binds to actual H05 CAS and completed row")
struct OrdinaryRepeatReadLedgerAdapterTests {
    private typealias Wire = OrdinaryWireHistory
    private typealias Adapter = OrdinaryRepeatReadLedgerAdapter<UUID>
    private typealias Policy = Adapter.Policy

    @Test("Committed physical anchor is historical only, pending/unknown/stale owners cannot qualify")
    func actualCheckpointBinding() throws {
        let f = try Fixture()
        let old = try #require(Adapter.capturedRequest(proof: f.proof, owner: f.wireOwner, scope: f.scope))
        let call = Wire.Call(id: "read-one", name: "list_dir", arguments: #"{"path":"."}"#)
        let output = "synthetic-result"
        let physical = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": "."], returnedText: output))
        let storedRead = try #require(OrdinaryPhysicalReadReceipt.verified(observation: physical,
            call: call.nativeCall, returnedText: output))
        let result = Wire.Result(callID: call.id, kind: .observed, wireText: output, physicalRead: storedRead)
        let pending = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [], wireWasAppended: false)))
        let observed = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [result], wireWasAppended: false)))
        let appended = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [result], wireWasAppended: true)))
        let final = Wire.StampedEvent(ordinal: 2, event: .assistant(.init("done")))
        _ = try f.checkpoint(previous: nil, revision: 0, events: [f.user])
        _ = try f.checkpoint(previous: 0, revision: 1, events: [f.user, pending])
        #expect(Adapter.anchor(afterCheckpoint: try f.snapshot(), request: old, eventOrdinal: 1,
                               callID: call.id, observation: physical) == nil)
        _ = try f.checkpoint(previous: 1, revision: 2, events: [f.user, observed])
        let snapshot = try f.snapshot()
        if case .native(let stored)? = snapshot.recordedTurns.first?.turn.events[1].event {
            #expect(stored.results.first?.physicalRead == storedRead)
        } else { Issue.record("missing H05 physical receipt") }
        let wrong = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": "other"], returnedText: output))
        #expect(Adapter.anchor(afterCheckpoint: snapshot, request: old, eventOrdinal: 1,
                               callID: call.id, observation: wrong) == nil)
        #expect(Adapter.anchor(afterCheckpoint: snapshot, request: old, eventOrdinal: 1,
                               callID: "wrong-call", observation: physical) == nil)
        let anchor = try #require(Adapter.anchor(afterCheckpoint: snapshot, request: old, eventOrdinal: 1,
                                                 callID: call.id, observation: physical))

        _ = try f.checkpoint(previous: 2, revision: 3, events: [f.user, appended])
        _ = try f.checkpoint(previous: 3, revision: 4, events: [f.user, appended, final])
        _ = try f.checkpoint(previous: 4, revision: 5, state: .completed,
                             events: [f.user, appended, final])
        #expect(f.bridge.saveOrdinaryWireMessage(.init(id: "assistant", role: .assistant, content: "done",
                                                      parts: [], isFinished: true),
            owner: f.owner, attemptID: f.wireOwner.attemptID, expectedStorage: f.storage, bodyRevision: 0))

        // A different actual authored row and shell form the current H04 proof.
        try f.database.insertMessage(id: "human-2", sessionId: f.owner.sessionID, role: "user", content: "Next")
        try f.database.insertMessage(id: "assistant-2", sessionId: f.owner.sessionID, role: "assistant", content: "", isFinished: false)
        let newSnapshot = try f.snapshot()
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: newSnapshot, owner: f.owner,
            expectedStorage: f.storage, currentUser: .init(sessionID: f.owner.sessionID, rowID: "human-2",
                content: .init("Next")), boundary: .persistedCurrentTurn(rawAuthoredText: "Next",
                    assistantID: "assistant-2", assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(prepared.currentAuthoredProof)
        let wireOwner = Wire.Owner(sessionID: f.owner.sessionID, userID: "human-2",
                                   assistantID: "assistant-2", attemptID: UUID())
        let live = try #require(Adapter.capturedRequest(proof: proof, owner: wireOwner, scope: f.scope))
        #expect(Adapter.classify(afterFreshSnapshot: snapshot, captured: live, live: live,
                                 call: call.nativeCall, anchor: anchor) == .noVerifiedPriorRead)
        #expect(Adapter.classify(afterFreshSnapshot: newSnapshot, captured: live, live: live,
                                 call: call.nativeCall, anchor: nil) == .noVerifiedPriorRead)
        #expect(Adapter.classify(afterFreshSnapshot: newSnapshot, captured: live, live: live,
                                 call: call.nativeCall, anchor: anchor) == .verifiedHistoryOnly)
        let nextVisit = Policy.Scope(sessionID: f.owner.sessionID, projectID: f.owner.storedProjectID,
            directory: f.owner.storedDirectory, storage: f.storage, visit: UUID(), accessRevision: f.scope.accessRevision)
        let back = try #require(Adapter.capturedRequest(proof: proof, owner: wireOwner, scope: nextVisit))
        #expect(Adapter.classify(afterFreshSnapshot: newSnapshot, captured: live, live: back,
                                 call: call.nativeCall, anchor: anchor) == .staleRequest)
        #expect(Adapter.classify(afterFreshSnapshot: newSnapshot, captured: back, live: back,
                                 call: call.nativeCall, anchor: anchor) == .noVerifiedPriorRead)
        let key = try #require(Policy.readKey(for: call.nativeCall))
        #expect(Adapter.classify(afterFreshSnapshot: newSnapshot, captured: live, live: live,
            call: call.nativeCall, anchor: anchor, fresh: .init(request: live, key: key))
            == .explicitFreshReadThroughNormalGate)
    }

    @Test("H05 refuses physical metadata on cached or mismatched result and disallows late retroactive proof")
    func rejectsInvalidEvidence() throws {
        let f = try Fixture()
        let old = try #require(Adapter.capturedRequest(proof: f.proof, owner: f.wireOwner, scope: f.scope))
        let call = Wire.Call(id: "read-one", name: "list_dir", arguments: #"{"path":"."}"#)
        let output = "synthetic"
        let physical = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": "."], returnedText: output))
        let receipt = try #require(OrdinaryPhysicalReadReceipt.verified(observation: physical,
            call: call.nativeCall, returnedText: output))
        func event(kind: Wire.ResultKind, wireText: String, physicalRead: OrdinaryPhysicalReadReceipt?) -> Wire.StampedEvent {
            .init(ordinal: 1, event: .native(.init(assistant: .init(""), calls: [call],
                results: [.init(callID: call.id, kind: kind, wireText: wireText, physicalRead: physicalRead)],
                wireWasAppended: false)))
        }
        _ = try f.checkpoint(previous: nil, revision: 0, events: [f.user])
        let pending = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""), calls: [call],
            results: [], wireWasAppended: false)))
        _ = try f.checkpoint(previous: 0, revision: 1, events: [f.user, pending])
        #expect(throws: OrdinaryWireLedgerError.invalidLedger) {
            _ = try f.checkpoint(previous: 1, revision: 2,
                 events: [f.user, event(kind: .cachedReplay, wireText: output, physicalRead: receipt)])
        }
        #expect(throws: OrdinaryWireLedgerError.invalidLedger) {
            _ = try f.checkpoint(previous: 1, revision: 2,
                 events: [f.user, event(kind: .observed, wireText: "different", physicalRead: receipt)])
        }
        _ = try f.checkpoint(previous: 1, revision: 2,
            events: [f.user, event(kind: .observed, wireText: output, physicalRead: nil)])
        #expect(Adapter.anchor(afterCheckpoint: try f.snapshot(), request: old, eventOrdinal: 1,
                               callID: call.id, observation: physical) == nil)
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(previous: 2, revision: 3,
                events: [f.user, event(kind: .observed, wireText: output, physicalRead: receipt)])
        }
    }

    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let storage: LocalCommandStorageStamp
        let proof: OrdinaryWireAuthoredProof
        let wireOwner: Wire.Owner
        let scope: Policy.Scope
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: "fixture", storedDirectory: "/fixture")
        let user = Wire.StampedEvent(ordinal: 0, event: .user(.init("Prepared human request")))

        init(database db: DatabaseManager = DatabaseManager.createInMemory()) throws {
            database = db
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
            let generation = try #require(db.startupReadReceipt)
            storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
            try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID, title: "Fixture", directory: owner.storedDirectory)
            try db.insertMessage(id: "human", sessionId: owner.sessionID, role: "user", content: "Authored")
            try db.insertMessage(id: "assistant", sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
            let snapshot = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: owner,
                expectedStorage: storage, currentUser: .init(sessionID: owner.sessionID, rowID: "human",
                    content: .init("Prepared human request")),
                boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: "assistant",
                    assistantPlaceholderBody: "", knownNotices: []))
            proof = try #require(prepared.currentAuthoredProof)
            wireOwner = .init(sessionID: owner.sessionID, userID: "human", assistantID: "assistant", attemptID: UUID())
            scope = .init(sessionID: owner.sessionID, projectID: owner.storedProjectID, directory: owner.storedDirectory,
                          storage: storage, visit: UUID(), accessRevision: UUID())
        }

        func snapshot() throws -> OrdinaryStoredHistorySnapshot {
            try database.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage, includeOrdinaryWireLedger: true)
        }

        func checkpoint(previous: Int?, revision: Int, state: Wire.TurnState = .inFlight,
                        events: [Wire.StampedEvent]) throws -> OrdinaryWireLedgerToken {
            try database.checkpointOrdinaryWireHistory(previousRevision: previous, revision: revision,
                turn: .init(owner: wireOwner, state: state, events: events), owner: owner,
                expectedStorage: storage, authoredProof: proof)
        }
    }
}
