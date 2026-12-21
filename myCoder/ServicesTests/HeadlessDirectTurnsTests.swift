import Foundation
import Observation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("3.1 · Direct без смонтированной панели")
struct HeadlessDirectTurnsTests {
    private struct Stub: ChatTransport {
        let reply: String
        let wait: Bool

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            #expect(request.tools == nil)
            #expect(request.messages.last?.content == "question-\(reply)")
            return AsyncThrowingStream { continuation in
                continuation.yield(.requestStarted)
                if wait { return }
                continuation.yield(.text(reply))
                continuation.yield(.finish(reason: "stop"))
                continuation.finish()
            }
        }
    }

    private struct CancelledTransport: ChatTransport {
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            Issue.record("Stop during transport construction must prevent a provider request")
            return AsyncThrowingStream { $0.finish() }
        }
    }

    private func database() -> DatabaseBridge {
        let db = DatabaseBridge(db: .createInMemory())
        for id in ["A", "B"] {
            db.createSession(id: id, projectId: ChatSession.standaloneProjectKey, title: id, directory: "")
        }
        return db
    }

    private func drain(_ turns: HeadlessDirectTurns, id: String) async throws {
        for _ in 0..<200 {
            if !turns.isRunning(id) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for \(id)")
    }

    @Test func independentHistoryAndDuplicateRejection() async throws {
        let turns = HeadlessDirectTurns()
        let db = database()
        let phases = TurnPhaseCenter()
        var receipts: [String: HeadlessDirectTurns.Receipt] = [:]
        for id in ["A", "B"] {
            receipts[id] = turns.start(sessionID: id, model: "model", message: "question-\(id)",
                                       systemPrompt: nil, bridge: db, phases: phases) { _ in Stub(reply: id, wait: false) }
        }
        let duplicate = turns.start(sessionID: "A", model: "model", message: "duplicate",
                                    systemPrompt: nil, bridge: db, phases: phases) { _ in Stub(reply: "", wait: false) }
        #expect(duplicate == nil)
        for id in ["A", "B"] {
            try await drain(turns, id: id)
            let messages = db.loadMessages(sessionId: id)
            #expect(messages.map(\.content) == ["question-\(id)", id])
            #expect(messages.last?.id == receipts[id]?.assistantID)
            #expect(messages.last?.isFinished == true)
            #expect(phases.phase(for: id) == .finished)
        }
    }

    @Test(arguments: [false, true])
    func cancelledBeforeFirstWriteLeavesNoSQLiteRow(cancelDuringPhasePublication: Bool) async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("headless-first-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer {
            AppLog.attempt("Remove headless first-write fixture") {
                try FileManager.default.removeItem(at: home)
            }
        }
        let manager = DatabaseManager(preparingAt: home.appendingPathComponent("fixture.sqlite"))
        let db = DatabaseBridge(db: manager)
        db.createSession(id: "A", projectId: ChatSession.standaloneProjectKey, title: "A", directory: "")
        let turns = HeadlessDirectTurns()
        let phases = TurnPhaseCenter()
        let (accepted, transportCalls) = await Task { @MainActor in
            if cancelDuringPhasePublication {
                withObservationTracking { _ = phases.phase(for: "A") } onChange: {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            } else {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            var started = 0
            let receipt = turns.start(sessionID: "A", model: "control", message: "question-A",
                                      systemPrompt: nil, bridge: db, phases: phases) { _ in
                started += 1
                return Stub(reply: "A", wait: false)
            }
            return (receipt != nil, started)
        }.value
        try await drain(turns, id: "A")
        #expect(!accepted)
        #expect(transportCalls == 0)
        #expect(db.loadMessages(sessionId: "A").map(\.content).isEmpty)
        #expect(!turns.isRunning("A"))
        #expect(phases.phase(for: "A") == (cancelDuringPhasePublication ? .cancelled : nil))
    }

    @Test func stopFromPreparingObserverCancelsBeforeFirstWriteWithoutBlockingNextTurn() async throws {
        let turns = HeadlessDirectTurns()
        let db = database()
        let phases = TurnPhaseCenter()
        withObservationTracking { _ = phases.phase(for: "A") } onChange: {
            MainActor.assumeIsolated {
                #expect(turns.isRunning("A"))
                #expect(turns.stop("A"))
            }
        }
        let refused = turns.start(sessionID: "A", model: "m", message: "question-A",
                                  systemPrompt: nil, bridge: db, phases: phases) { _ in
            Issue.record("A cancelled reservation must not create a transport")
            return Stub(reply: "A", wait: false)
        }
        #expect(refused == nil)
        #expect(!turns.isRunning("A"))
        #expect(phases.phase(for: "A") == .cancelled)
        #expect(db.loadMessages(sessionId: "A").isEmpty)

        let retry = try #require(turns.start(sessionID: "A", model: "m", message: "question-A",
                                           systemPrompt: nil, bridge: db, phases: phases) { _ in
            Stub(reply: "A", wait: false)
        })
        try await drain(turns, id: "A")
        let rows = db.loadMessages(sessionId: "A")
        #expect(rows.map(\.content) == ["question-A", "A"])
        #expect(rows.last?.id == retry.assistantID)
    }

    @Test func reentrantReplacementAfterPhaseRemovalCannotTakeReservedChat() async throws {
        let turns = HeadlessDirectTurns()
        let db = database()
        let phases = TurnPhaseCenter()
        withObservationTracking { _ = phases.phase(for: "A") } onChange: {
            MainActor.assumeIsolated {
                phases.remove(sessionID: "A")
                let replacement = turns.start(sessionID: "A", model: "m", message: "question-unexpected",
                                              systemPrompt: nil, bridge: db, phases: phases) { _ in
                    Stub(reply: "unexpected", wait: false)
                }
                #expect(replacement == nil)
            }
        }
        let displaced = turns.start(sessionID: "A", model: "m", message: "question-A",
                                    systemPrompt: nil, bridge: db, phases: phases) { _ in
            Issue.record("A removed phase must not create a transport")
            return Stub(reply: "A", wait: false)
        }
        #expect(displaced == nil)
        #expect(!turns.isRunning("A"))
        #expect(phases.phase(for: "A") == nil)
        #expect(db.loadMessages(sessionId: "A").isEmpty)
        try await drain(turns, id: "A")
    }

    @Test func stopDuringSynchronousTransportConstructionKeepsNormalTerminalReceipt() async throws {
        let turns = HeadlessDirectTurns()
        let db = database()
        let phases = TurnPhaseCenter()
        var factoryCalls = 0
        let received = try #require(turns.start(sessionID: "A", model: "m", message: "question-A",
                                               systemPrompt: nil, bridge: db, phases: phases) { _ in
            factoryCalls += 1
            #expect(db.loadMessages(sessionId: "A").map(\.content) == ["question-A"])
            #expect(turns.stop("A"))
            return CancelledTransport()
        })
        #expect(factoryCalls == 1)
        try await drain(turns, id: "A")
        let rows = db.loadMessages(sessionId: "A")
        #expect(rows.map(\.content) == ["question-A", "Turn cancelled"])
        #expect(rows.last?.id == received.assistantID)
        #expect(rows.last?.isFinished == true)
        #expect(received.error == "Turn cancelled")
        #expect(phases.phase(for: "A") == .cancelled)
    }

    @Test func stopIsScopedAndDoesNotCompleteAsAnswer() async throws {
        let turns = HeadlessDirectTurns()
        let db = database()
        let phases = TurnPhaseCenter()
        let first = turns.start(sessionID: "A", model: "m", message: "question-A",
                                systemPrompt: nil, bridge: db, phases: phases) { _ in Stub(reply: "A", wait: true) }
        _ = turns.start(sessionID: "B", model: "m", message: "question-B",
                        systemPrompt: nil, bridge: db, phases: phases) { _ in Stub(reply: "B", wait: false) }
        try await drain(turns, id: "B")
        #expect(turns.stop("A"))
        try await drain(turns, id: "A")
        #expect(phases.phase(for: "A") == .cancelled)
        #expect(first?.error == "Turn cancelled")
        #expect(!turns.stop("A"))
        #expect(phases.phase(for: "B") == .finished)
        #expect(db.loadMessages(sessionId: "B").last?.content == "B")
    }
}
