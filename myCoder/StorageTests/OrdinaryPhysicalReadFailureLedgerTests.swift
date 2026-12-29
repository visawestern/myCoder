import Foundation
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@Suite("Ordinary typed physical failure ledger", .serialized)
struct OrdinaryPhysicalReadFailureLedgerTests {
    private typealias Wire = OrdinaryWireHistory
    private typealias Observation = OrdinaryPhysicalLocalReadFailureObservation
    private typealias Receipt = OrdinaryPhysicalReadFailureReceipt

    @Test("Actual private missing read and typed window failure persist, reopen, and do not enter provider proof")
    func nativeAndEmulatedReopen() throws {
        let scratch = try TestDatabaseScratch.directory("ordinary-failure-ledger").resolvingSymlinksInPath()
        defer { TestDatabaseScratch.cleanup(scratch) }
        let url = scratch.appendingPathComponent("failure.sqlite")
        let f = try Fixture(database: DatabaseManager(preparingAt: url))
        defer { f.database.disconnectForReset() }
        let nativeCall = Wire.Call(id: "missing-list", name: "list_dir", arguments: #"{"path":"missing"}"#)
        let nativeText = "synthetic missing result"
        let actualError: any Error
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: scratch.appendingPathComponent("missing").path)
            Issue.record("Missing synthetic directory unexpectedly exists")
            return
        } catch { actualError = error }
        let local = try #require(Observation.failedIO(tool: .listDir, normalizedArguments: ["path": "missing"],
                                                      error: actualError, returnedText: nativeText))
        let nativeReceipt = try #require(Receipt.verified(observation: local, call: nativeCall.nativeCall, returnedText: nativeText))
        #expect(nativeReceipt.fact == .pathMissing)
        let nativeResult = Wire.Result(callID: nativeCall.id, kind: .observed, wireText: nativeText,
                                       physicalReadFailure: nativeReceipt)
        func native(_ results: [Wire.Result], appended: Bool) -> Wire.StampedEvent {
            .init(ordinal: 1, event: .native(.init(assistant: .init(""), calls: [nativeCall],
                results: results, wireWasAppended: appended)))
        }

        let emulatedCall = Wire.Call(id: "window", name: "read_file", arguments: #"{"path":"sample.txt","offset":8}"#,
                                      source: .emulatedText)
        let emulatedText = "synthetic window failure"
        let window = try #require(Observation.failedWindow(normalizedArguments: ["path": "sample.txt", "offset": "8"],
                                                          offset: 8, actualLineCount: 2, returnedText: emulatedText))
        let emulatedReceipt = try #require(Receipt.verified(observation: window, call: emulatedCall.nativeCall,
                                                           returnedText: emulatedText))
        let pendingTool = Wire.HistoricalTool(name: emulatedCall.name, recordedID: emulatedCall.id,
            recordedArguments: emulatedCall.arguments, recordedResult: nil)
        let completedTool = Wire.HistoricalTool(name: emulatedCall.name, recordedID: emulatedCall.id,
            recordedArguments: emulatedCall.arguments, recordedResult: emulatedText, resultKind: .observed,
            physicalReadFailure: emulatedReceipt)
        func emulated(_ tool: Wire.HistoricalTool, feedback: String?) -> Wire.StampedEvent {
            .init(ordinal: 2, event: .emulated(.init(assistant: .init(""), observations: [tool], postedFeedback: feedback)))
        }

        _ = try f.checkpoint(previous: nil, revision: 0, events: [f.user])
        _ = try f.checkpoint(previous: 0, revision: 1, events: [f.user, native([], appended: false)])
        _ = try f.checkpoint(previous: 1, revision: 2, events: [f.user, native([nativeResult], appended: false)])
        let exactNative = native([nativeResult], appended: true)
        _ = try f.checkpoint(previous: 2, revision: 3, events: [f.user, exactNative])
        _ = try f.checkpoint(previous: 3, revision: 4, events: [f.user, exactNative, emulated(pendingTool, feedback: nil)])
        _ = try f.checkpoint(previous: 4, revision: 5, events: [f.user, exactNative, emulated(completedTool, feedback: nil)])
        let exactEmulated = emulated(completedTool, feedback: emulatedText)
        _ = try f.checkpoint(previous: 5, revision: 6, events: [f.user, exactNative, exactEmulated])
        let final = Wire.StampedEvent(ordinal: 3, event: .assistant(.init("Corrected")))
        _ = try f.checkpoint(previous: 6, revision: 7, events: [f.user, exactNative, exactEmulated, final])
        _ = try f.checkpoint(previous: 7, revision: 8, state: .completed,
                             events: [f.user, exactNative, exactEmulated, final])
        #expect(f.bridge.saveOrdinaryWireMessage(.init(id: "assistant", role: .assistant, content: "Corrected", isFinished: true),
            owner: f.owner, attemptID: f.wireOwner.attemptID, expectedStorage: f.storage, bodyRevision: 0))

        f.database.disconnectForReset()
        let reopened = DatabaseManager(preparingAt: url)
        defer { reopened.disconnectForReset() }
        let generation = try #require(reopened.startupReadReceipt)
        let storage = try #require(reopened.localCommandStorageStamp(expectedGeneration: generation))
        let snapshot = try reopened.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: storage,
                                                              includeOrdinaryWireLedger: true)
        let durable = try #require(snapshot.recordedTurns.first)
        #expect(durable.turn.owner.attemptID == f.wireOwner.attemptID && durable.revision == 8)
        guard case .native(let nativeBatch) = durable.turn.events[1].event,
              case .emulated(let textBatch) = durable.turn.events[2].event else {
            Issue.record("Exact native/text batches missing")
            return
        }
        #expect(nativeBatch.results[0].physicalReadFailure == nativeReceipt && nativeBatch.results[0].physicalRead == nil)
        #expect(nativeBatch.results[0].wireText == nativeText)
        #expect(textBatch.observations[0].physicalReadFailure == emulatedReceipt && textBatch.observations[0].physicalRead == nil)
        #expect(textBatch.observations[0].recordedResult == emulatedText)
        let archive = durable.turn.providerArchiveView()
        let archiveJSON = String(decoding: try OrdinaryWireLedgerCodec.encode(archive), as: UTF8.self)
        #expect(!archiveJSON.contains("physicalReadFailure"))
        #expect(archiveJSON.contains(nativeText) && archiveJSON.contains(emulatedText))
        let current = Wire.CurrentUser(sessionID: f.owner.sessionID, rowID: "later", content: .init("Continue"))
        for dialect in [Wire.Dialect.native, .text] {
            let wire = try Wire.project([.recorded(durable.turn)], currentUser: current, systemPrompt: nil, dialect: dialect)
            let output = wire.map(\.message.content).joined(separator: "\n")
            #expect(!output.contains("physicalReadFailure"))
            #expect(output.contains(nativeText) && output.contains(emulatedText))
        }
    }

    @Test("Forged, conflicting, cached, missing-result or retroactive failure proof is declined")
    func invalidEvidenceAndImmutableObservation() throws {
        let f = try Fixture(database: DatabaseManager.createInMemory())
        let call = Wire.Call(id: "read", name: "list_dir", arguments: #"{"path":"."}"#)
        let output = "observed synthetic text"
        let observation = try #require(Observation.failedIO(tool: .listDir, normalizedArguments: ["path": "."],
            error: NSError(domain: NSPOSIXErrorDomain, code: Int(POSIXErrorCode.EAGAIN.rawValue)), returnedText: output))
        let receipt = try #require(Receipt.verified(observation: observation, call: call.nativeCall, returnedText: output))
        let successful = try #require(OrdinaryPhysicalLocalReadObservation(successfulPhysicalTool: .listDir,
            normalizedArguments: ["path": "."], returnedText: output))
        let successReceipt = try #require(OrdinaryPhysicalReadReceipt.verified(observation: successful,
            call: call.nativeCall, returnedText: output))
        func event(_ result: Wire.Result?) -> Wire.StampedEvent {
            .init(ordinal: 1, event: .native(.init(assistant: .init(""), calls: [call],
                results: result.map { [$0] } ?? [], wireWasAppended: false)))
        }
        _ = try f.checkpoint(previous: nil, revision: 0, events: [f.user])
        _ = try f.checkpoint(previous: 0, revision: 1, events: [f.user, event(nil)])
        let invalid: [Wire.Result] = [
            .init(callID: call.id, kind: .cachedReplay, wireText: output, physicalReadFailure: receipt),
            .init(callID: call.id, kind: .observed, wireText: output + "!", physicalReadFailure: receipt),
            .init(callID: call.id, kind: .observed, wireText: nil, physicalReadFailure: receipt),
            .init(callID: call.id, kind: .observed, wireText: output, physicalRead: successReceipt, physicalReadFailure: receipt)
        ]
        for result in invalid {
            #expect(throws: OrdinaryWireLedgerError.invalidLedger) {
                _ = try f.checkpoint(previous: 1, revision: 2, events: [f.user, event(result)])
            }
        }
        let original = Wire.Result(callID: call.id, kind: .observed, wireText: output)
        _ = try f.checkpoint(previous: 1, revision: 2, events: [f.user, event(original)])
        let retroactive = Wire.Result(callID: call.id, kind: .observed, wireText: output, physicalReadFailure: receipt)
        #expect(throws: OrdinaryWireLedgerError.staleAttempt) {
            _ = try f.checkpoint(previous: 2, revision: 3, events: [f.user, event(retroactive)])
        }
        let snapshot = try f.database.readOrdinaryStoredHistory(owner: f.owner, expectedStorage: f.storage,
                                                                includeOrdinaryWireLedger: true)
        let recorded = try #require(snapshot.recordedTurns.first)
        #expect(recorded.revision == 2)
        guard case .native(let batch) = recorded.turn.events[1].event else {
            Issue.record("Original observed result missing")
            return
        }
        #expect(batch.results[0].physicalReadFailure == nil && batch.results[0].wireText == output)
    }

    private struct Fixture {
        let database: DatabaseManager
        let bridge: DatabaseBridge
        let storage: LocalCommandStorageStamp
        let proof: OrdinaryWireAuthoredProof
        let owner = OrdinaryStoredHistoryOwner(sessionID: "fixture-chat", storedProjectID: "fixture", storedDirectory: "/fixture")
        let user = Wire.StampedEvent(ordinal: 0, event: .user(.init("Prepared fixture request")))
        let wireOwner: Wire.Owner

        init(database db: DatabaseManager) throws {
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
                    content: .init("Prepared fixture request")),
                boundary: .persistedCurrentTurn(rawAuthoredText: "Authored", assistantID: "assistant",
                    assistantPlaceholderBody: "", knownNotices: []))
            proof = try #require(prepared.currentAuthoredProof)
            wireOwner = .init(sessionID: owner.sessionID, userID: "human", assistantID: "assistant", attemptID: UUID())
        }

        func checkpoint(previous: Int?, revision: Int, state: Wire.TurnState = .inFlight,
                        events: [Wire.StampedEvent]) throws -> OrdinaryWireLedgerToken {
            try database.checkpointOrdinaryWireHistory(previousRevision: previous, revision: revision,
                turn: .init(owner: wireOwner, state: state, events: events), owner: owner,
                expectedStorage: storage, authoredProof: proof)
        }
    }
}
