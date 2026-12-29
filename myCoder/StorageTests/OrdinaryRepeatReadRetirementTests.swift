import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("H05 same-row retry keeps prior physical reads as history only")
struct OrdinaryRepeatReadRetirementTests {
    private typealias Wire = OrdinaryWireHistory
    private typealias Adapter = OrdinaryRepeatReadLedgerAdapter<UUID>
    private typealias Policy = Adapter.Policy

    @Test("Retired physical receipt survives SQL, is stripped from provider archive, and never grants stale read replay")
    func retryArchiveAndFreshUserRequest() throws {
        let f = try Fixture()
        let first = f.wireOwner(userID: "human", assistantID: "assistant")
        let firstRequest = try #require(Adapter.capturedRequest(proof: f.proof, owner: first, scope: f.scope))
        let call = Wire.Call(id: "old-read", name: "list_dir", arguments: #"{"path":"."}"#)
        let output = "OLD_PHYSICAL_ONLY_RESULT"
        let physical = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": "."], returnedText: output))
        let readReceipt = try #require(OrdinaryPhysicalReadReceipt.verified(observation: physical,
            call: call.nativeCall, returnedText: output))
        let result = Wire.Result(callID: call.id, kind: .observed, wireText: output, physicalRead: readReceipt)
        let pending = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [], wireWasAppended: false)))
        let observed = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [result], wireWasAppended: false)))
        let appended = Wire.StampedEvent(ordinal: 1, event: .native(.init(assistant: .init(""),
            calls: [call], results: [result], wireWasAppended: true)))
        let oldFinal = Wire.StampedEvent(ordinal: 2, event: .assistant(.init("OLD_FINAL")))
        _ = try f.checkpoint(first, proof: f.proof, previous: nil, revision: 0, events: [f.user])
        _ = try f.checkpoint(first, proof: f.proof, previous: 0, revision: 1, events: [f.user, pending])
        _ = try f.checkpoint(first, proof: f.proof, previous: 1, revision: 2, events: [f.user, observed])
        let pendingSnapshot = try f.snapshot()
        let oldAnchor = try #require(Adapter.anchor(afterCheckpoint: pendingSnapshot, request: firstRequest,
            eventOrdinal: 1, callID: call.id, observation: physical))
        _ = try f.checkpoint(first, proof: f.proof, previous: 2, revision: 3, events: [f.user, appended])
        _ = try f.checkpoint(first, proof: f.proof, previous: 3, revision: 4, events: [f.user, appended, oldFinal])
        _ = try f.checkpoint(first, proof: f.proof, previous: 4, revision: 5, state: .completed,
                             events: [f.user, appended, oldFinal])
        let oldPresentation = Message(id: "assistant", role: .assistant, content: "OLD_FINAL",
            parts: [.toolCall(name: call.name, args: call.arguments, result: output, callID: call.id)],
            isFinished: true)
        #expect(f.bridge.saveOrdinaryWireMessage(oldPresentation, owner: f.owner, attemptID: first.attemptID,
            expectedStorage: f.storage, bodyRevision: 0))
        let preRetry = try f.snapshot()

        // Explicit same-row retry is a new attempt, not a proof of a newly
        // executed tool or a request to replay all of the previous actions.
        let retry = try f.database.prepareOrdinaryWireRetryProof(owner: f.owner, assistantID: "assistant",
            priorAttemptID: first.attemptID, expectedRevision: 5, expectedBodyRevision: 0,
            expectedStorage: f.storage, currentUser: f.currentUser, rawAuthoredText: "Authored",
            knownNotices: [], confirmedNoLiveAttempt: true)
        let successor = f.wireOwner(userID: "human", assistantID: "assistant")
        _ = try f.database.checkpointOrdinaryWireHistory(previousRevision: nil, revision: 0,
            turn: .init(owner: successor, state: .inFlight, events: [f.user]),
            owner: f.owner, expectedStorage: f.storage, authoredProof: retry.authoredProof, retrying: retry)
        let retryRequest = try #require(Adapter.capturedRequest(proof: retry.authoredProof,
            owner: successor, scope: f.scope))
        let retrySnapshot = try f.snapshot()
        let prior = try #require(retrySnapshot.recordedTurns.first { $0.turn.owner.attemptID == first.attemptID })
        #expect(!prior.isCurrent)
        #expect(prior.retiredPresentation?.body == "OLD_FINAL")
        #expect(prior.retiredPresentation?.parts.contains {
            $0.kind == "tool_call" && $0.toolResult == output
        } == true)
        if case .native(let retiredBatch) = prior.turn.events[1].event {
            #expect(retiredBatch.results.first?.physicalRead == readReceipt)
            #expect(retiredBatch.results.first?.wireText == output)
        } else { Issue.record("retired native read not kept") }
        #expect(retrySnapshot.entries.last?.record.content == "")
        #expect(Adapter.anchor(afterCheckpoint: retrySnapshot, request: firstRequest,
                               eventOrdinal: 1, callID: call.id, observation: physical) == nil)
        #expect(Adapter.classify(afterFreshSnapshot: retrySnapshot, captured: retryRequest, live: retryRequest,
                                 call: call.nativeCall, anchor: oldAnchor) == .noVerifiedPriorRead)
        // Even an accidentally retained *pre-retirement* snapshot cannot
        // manufacture a current resource version or permit another read.
        #expect(Adapter.classify(afterFreshSnapshot: preRetry, captured: retryRequest, live: retryRequest,
                                 call: call.nativeCall, anchor: oldAnchor) != .verifiedReadEligibleAfterNormalGate)
        let key = try #require(Policy.readKey(for: call.nativeCall))
        #expect(Adapter.classify(afterFreshSnapshot: retrySnapshot, captured: retryRequest, live: retryRequest,
            call: call.nativeCall, anchor: oldAnchor, fresh: .init(request: firstRequest, key: key))
            == .staleRequest)
        // A separately and explicitly bound refresh uses the ordinary
        // permission gate, never the previous result or approval.
        #expect(Adapter.classify(afterFreshSnapshot: retrySnapshot, captured: retryRequest, live: retryRequest,
            call: call.nativeCall, anchor: oldAnchor, fresh: .init(request: retryRequest, key: key))
            == .explicitFreshReadThroughNormalGate)
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(first, proof: f.proof, previous: 5, revision: 6, state: .completed,
                                 events: [f.user, appended, oldFinal])
        }
        #expect(!f.bridge.saveOrdinaryWireMessage(oldPresentation, owner: f.owner, attemptID: first.attemptID,
            expectedStorage: f.storage, bodyRevision: 1))

        // Finish the successor without a physical result. Only then append
        // an actual independent authored row for the next request.
        let successorFinal = Wire.StampedEvent(ordinal: 1, event: .assistant(.init("SUCCESSOR_FINAL")))
        _ = try f.checkpoint(successor, proof: retry.authoredProof, previous: 0, revision: 1,
                             events: [f.user, successorFinal])
        _ = try f.checkpoint(successor, proof: retry.authoredProof, previous: 1, revision: 2, state: .completed,
                             events: [f.user, successorFinal])
        #expect(f.bridge.saveOrdinaryWireMessage(Message(id: "assistant", role: .assistant,
            content: "SUCCESSOR_FINAL", parts: [], isFinished: true), owner: f.owner,
            attemptID: successor.attemptID, expectedStorage: f.storage, bodyRevision: 0))
        try f.database.insertMessage(id: "human-next", sessionId: f.owner.sessionID, role: "user", content: "Check again")
        try f.database.insertMessage(id: "assistant-next", sessionId: f.owner.sessionID, role: "assistant", content: "", isFinished: false)
        let nextSnapshot = try f.snapshot()
        let nextUser = Wire.CurrentUser(sessionID: f.owner.sessionID, rowID: "human-next", content: .init("Check again"))
        let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: nextSnapshot, owner: f.owner,
            expectedStorage: f.storage, currentUser: nextUser,
            boundary: .persistedCurrentTurn(rawAuthoredText: "Check again", assistantID: "assistant-next",
                assistantPlaceholderBody: "", knownNotices: []))
        let nextProof = try #require(prepared.currentAuthoredProof)
        let nextOwner = f.wireOwner(userID: "human-next", assistantID: "assistant-next")
        let nextRequest = try #require(Adapter.capturedRequest(proof: nextProof, owner: nextOwner, scope: f.scope))
        #expect(Adapter.classify(afterFreshSnapshot: nextSnapshot, captured: nextRequest, live: nextRequest,
            call: call.nativeCall, anchor: oldAnchor) == .noVerifiedPriorRead)
        #expect(Adapter.classify(afterFreshSnapshot: nextSnapshot, captured: nextRequest, live: nextRequest,
            call: call.nativeCall, anchor: oldAnchor, fresh: .init(request: nextRequest, key: key))
            == .explicitFreshReadThroughNormalGate)

        // Retired raw display + wire result survive as explicitly historical
        // host data, never a replayable native tool message. Physical digest
        // metadata is storage-only in both provider dialects.
        let dialects: [Wire.Dialect] = [.native, .text]
        for dialect in dialects {
            let entries = try Wire.project(prepared.prior, currentUser: nextUser, systemPrompt: nil, dialect: dialect)
            let messages = entries.map(\.message)
            let historical = entries.filter { $0.provenance == .historical }.map { $0.message.content }.joined(separator: "\n")
            #expect(historical.contains(output))
            #expect(historical.contains("OLD_FINAL"))
            #expect(!messages.contains { $0.role == "tool" || $0.toolCallID != nil })
            #expect(!messages.contains { $0.content.contains("physicalRead") || $0.content.contains("callKeySHA256") })
        }

        // A -> B -> newly visited A: current persisted row IDs and attempt
        // are unchanged, but the live visit is not the captured visit.
        let visitB = UUID()
        let middleScope = Policy.Scope(sessionID: "fixture-b", projectID: f.owner.storedProjectID,
            directory: f.owner.storedDirectory, storage: f.storage, visit: visitB,
            accessRevision: f.scope.accessRevision)
        let middleOwner = Wire.Owner(sessionID: "fixture-b", userID: "other-user",
                                     assistantID: "other-assistant", attemptID: UUID())
        let middleStored = OrdinaryStoredHistoryOwner(sessionID: "fixture-b",
            storedProjectID: f.owner.storedProjectID, storedDirectory: f.owner.storedDirectory)
        try f.database.insertMessage(id: "other-user", sessionId: "fixture-b", role: "user", content: "Other")
        try f.database.insertMessage(id: "other-assistant", sessionId: "fixture-b", role: "assistant", content: "", isFinished: false)
        let middleSnapshot = try f.database.readOrdinaryStoredHistory(owner: middleStored,
            expectedStorage: f.storage, includeOrdinaryWireLedger: true)
        let middleUser = Wire.CurrentUser(sessionID: "fixture-b", rowID: "other-user", content: .init("Other"))
        let middlePrepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: middleSnapshot, owner: middleStored,
            expectedStorage: f.storage, currentUser: middleUser,
            boundary: .persistedCurrentTurn(rawAuthoredText: "Other", assistantID: "other-assistant",
                assistantPlaceholderBody: "", knownNotices: []))
        let middleProof = try #require(middlePrepared.currentAuthoredProof)
        let middle = try #require(Adapter.capturedRequest(proof: middleProof, owner: middleOwner, scope: middleScope))
        let backScope = Policy.Scope(sessionID: f.owner.sessionID, projectID: f.owner.storedProjectID,
            directory: f.owner.storedDirectory, storage: f.storage, visit: UUID(),
            accessRevision: f.scope.accessRevision)
        let back = try #require(Adapter.capturedRequest(proof: nextProof, owner: nextOwner, scope: backScope))
        let backSnapshot = try f.snapshot()
        #expect(Adapter.classify(afterFreshSnapshot: middleSnapshot, captured: nextRequest, live: middle,
            call: call.nativeCall, anchor: oldAnchor) == .staleRequest)
        #expect(Adapter.classify(afterFreshSnapshot: backSnapshot, captured: nextRequest, live: back,
            call: call.nativeCall, anchor: oldAnchor) == .staleRequest)
        #expect(Adapter.classify(afterFreshSnapshot: backSnapshot, captured: back, live: back,
            call: call.nativeCall, anchor: oldAnchor, fresh: .init(request: nextRequest, key: key)) == .staleRequest)
        #expect(Adapter.classify(afterFreshSnapshot: backSnapshot, captured: back, live: back,
            call: call.nativeCall, anchor: oldAnchor, fresh: .init(request: back, key: key))
            == .explicitFreshReadThroughNormalGate)
    }

    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: "fixture", storedDirectory: "/fixture")
        let storage: LocalCommandStorageStamp
        let proof: OrdinaryWireAuthoredProof
        let scope: Policy.Scope
        let user = Wire.StampedEvent(ordinal: 0, event: .user(.init("Prepared human request")))
        var currentUser: Wire.CurrentUser {
            .init(sessionID: owner.sessionID, rowID: "human", content: .init("Prepared human request"))
        }

        init(database db: DatabaseManager = DatabaseManager.createInMemory()) throws {
            database = db
            bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
            let generation = try #require(db.startupReadReceipt)
            storage = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
            try db.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
            for id in [owner.sessionID, "fixture-b"] {
                try db.insertSession(id: id, projectId: owner.storedProjectID, title: id, directory: owner.storedDirectory)
            }
            try db.insertMessage(id: "human", sessionId: owner.sessionID, role: "user", content: "Authored")
            try db.insertMessage(id: "assistant", sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
            let snap = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage)
            let prepared = try OrdinaryStoredHistoryProjection.prepare(snapshot: snap, owner: owner,
                expectedStorage: storage, currentUser: .init(sessionID: owner.sessionID, rowID: "human",
                    content: .init("Prepared human request")),
                boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: "assistant",
                    assistantPlaceholderBody: "", knownNotices: []))
            proof = try #require(prepared.currentAuthoredProof)
            scope = .init(sessionID: owner.sessionID, projectID: owner.storedProjectID, directory: owner.storedDirectory,
                          storage: storage, visit: UUID(), accessRevision: UUID())
        }

        func wireOwner(userID: String, assistantID: String) -> Wire.Owner {
            .init(sessionID: owner.sessionID, userID: userID, assistantID: assistantID, attemptID: UUID())
        }

        func snapshot() throws -> OrdinaryStoredHistorySnapshot {
            try database.readOrdinaryStoredHistory(owner: owner, expectedStorage: storage, includeOrdinaryWireLedger: true)
        }

        func checkpoint(_ attempt: Wire.Owner, proof: OrdinaryWireAuthoredProof, previous: Int?, revision: Int,
                        state: Wire.TurnState = .inFlight, events: [Wire.StampedEvent]) throws -> OrdinaryWireLedgerToken {
            try database.checkpointOrdinaryWireHistory(previousRevision: previous, revision: revision,
                turn: .init(owner: attempt, state: state, events: events), owner: owner,
                expectedStorage: storage, authoredProof: proof)
        }
    }
}
