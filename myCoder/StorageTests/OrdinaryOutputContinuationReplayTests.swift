import Foundation
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Exact ordinary output continuation replay")
struct OrdinaryOutputContinuationReplayTests {
    private typealias Wire = OrdinaryWireHistory

    @Test("Typed stitched final body replays both distinct raw provider fragments once")
    func stitched() throws {
        try verify(body: "Beginning ending.", first: "Beginning ", second: "ending.", expectsReplay: true)
        try verify(body: "Unrelated display", first: "Beginning ", second: "ending.", expectsReplay: false)
        let long = String(repeating: "exact body ", count: 70)
        try verify(body: long + "suffix", first: long, second: long + "suffix", expectsReplay: true)
        try verify(body: long, first: long, second: long, expectsReplay: false)
    }

    private func verify(body: String, first: String, second: String, expectsReplay: Bool) throws {
        let db = DatabaseManager.createInMemory()
        let owner = OrdinaryStoredHistoryOwner(sessionID: "continuation-chat", storedProjectID: "fixture",
                                               storedDirectory: "/synthetic/continuation")
        try db.insertProject(id: owner.storedProjectID, name: "Fixture", path: owner.storedDirectory)
        try db.insertSession(id: owner.sessionID, projectId: owner.storedProjectID, title: "Fixture", directory: owner.storedDirectory)
        try db.insertMessage(id: "human", sessionId: owner.sessionID, role: "user", content: "Authored")
        try db.insertMessage(id: "assistant", sessionId: owner.sessionID, role: "assistant", content: "", isFinished: false)
        let generation = try #require(db.startupReadReceipt)
        let stamp = try #require(db.localCommandStorageStamp(expectedGeneration: generation))
        let snapshot = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        let current = Wire.CurrentUser(sessionID: owner.sessionID, rowID: "human", content: .init("Authored"))
        let p = try OrdinaryStoredHistoryProjection.prepare(snapshot: snapshot, owner: owner, expectedStorage: stamp,
            currentUser: current, boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: "assistant",
                assistantPlaceholderBody: "", knownNotices: []))
        let proof = try #require(p.currentAuthoredProof)
        let attempt = Wire.Owner(sessionID: owner.sessionID, userID: "human", assistantID: "assistant", attemptID: UUID())
        let events: [Wire.StampedEvent] = [.init(ordinal: 0,event: .user(current.content)),
            .init(ordinal: 1,event: .assistant(.init(first))),
            .init(ordinal: 2,event: .host(.init(kind: .outputContinuation, content: "Continue output"))),
            .init(ordinal: 3,event: .assistant(.init(second)))]
        for i in events.indices {
            _ = try db.checkpointOrdinaryWireHistory(previousRevision: i == 0 ? nil : i - 1, revision: i,
                turn: .init(owner: attempt, state: .inFlight, events: Array(events.prefix(i + 1))),
                owner: owner, expectedStorage: stamp, authoredProof: proof)
        }
        _ = try db.checkpointOrdinaryWireHistory(previousRevision: 3, revision: 4,
            turn: .init(owner: attempt, state: .completed, events: events), owner: owner,
            expectedStorage: stamp, authoredProof: proof)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: owner.storedDirectory))
        #expect(bridge.saveOrdinaryWireMessage(Message(id: "assistant", role: .assistant, content: body,
            parts: [.text(body)], isFinished: true), owner: owner, attemptID: attempt.attemptID,
            expectedStorage: stamp, bodyRevision: 0))
        let saved = try db.readOrdinaryStoredHistory(owner: owner, expectedStorage: stamp, includeOrdinaryWireLedger: true)
        let next = try OrdinaryStoredHistoryProjection.prepare(snapshot: saved, owner: owner, expectedStorage: stamp,
            currentUser: .init(sessionID: owner.sessionID, rowID: "next", content: .init("Continue")), boundary: .beforeUserAppend)
        if expectsReplay {
            #expect(next.prior.count == 1)
            guard let item = next.prior.first, case .recorded(let turn) = item else {
                Issue.record("Exact continuation was not replayed"); return
            }
            let messages = try Wire.project([.recorded(turn)], currentUser: next.currentUser, systemPrompt: nil, dialect: .native)
            #expect(messages.filter { $0.message.role == "assistant" }.map { $0.message.content } == [first, second])
        } else {
            #expect(next.prior.count == 2)
            guard let item = next.prior.last, case .historical(let row) = item else {
                Issue.record("Unmatched display was suppressed"); return
            }
            #expect(row.pieces.contains { piece in
                if case .content(let value) = piece { return value.text == body }
                return false
            })
        }
    }
}
