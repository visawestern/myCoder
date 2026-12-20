import Foundation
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
