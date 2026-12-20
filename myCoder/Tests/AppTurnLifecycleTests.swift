import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderServicesLogging
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

/// Ordinary product phase/disk acceptance without a live provider or tools.
/// The cancellation hits a suspended fixture tool, not a held network chunk.
@MainActor
@Suite("4.3 · Stop and reopening an interrupted chat", .timeLimit(.minutes(1)))
struct AppTurnLifecycleTests {
    nonisolated private static let chat = "synthetic-lifecycle-chat"

    @Test("Stop clears activity while an old read drains; a new turn in the same chat is untouched")
    func stopDuringToolThenResend() async throws {
        try #require(TestRunDetector.isRunningTests)
        let app = makeApp(bridge: DatabaseBridge(db: .createInMemory()))
        let phases = app.environment.turnPhases
        let old = app.beginGeneration(sessionID: Self.chat, assistantID: "old", awaitingDispatch: true)
        let executor = HeldRead()
        let recorder = EventRecorder(phases: phases, turn: old)
        let engine = TurnEngine(transport: NativeToolFixture(), executor: executor, approvals: AllowFixture())
        let task = Task {
            try await engine.run(TurnRequest(messages: [], model: "fixture")) {
                await recorder.record($0)
            }
        }
        defer {
            task.cancel()
            Task { await executor.release() }
        }

        try await waitForTool(executor)
        #expect(phases.phase(for: Self.chat) == .executingTool(tool: "read_file"))
        #expect(app.streamingSessionIDs == [Self.chat])
        #expect(app.isStreaming)
        app.environment.console.store.setStatus(sessionID: Self.chat, "old activity status")

        // Same task cancellation and captured-turn transition used by Stop;
        // the fixture does not mount the button or run read_file on disk.
        task.cancel()
        try #require(app.endGeneration(old, phase: .cancelled))
        #expect(phases.phase(for: Self.chat) == .cancelled)
        #expect(app.streamingSessionIDs.isEmpty)
        #expect(!app.isStreaming)
        #expect(app.environment.console.store.status(sessionID: Self.chat) == nil)

        let replacement = app.beginGeneration(sessionID: Self.chat, assistantID: "new")
        app.environment.console.store.setStatus(sessionID: Self.chat, "new activity status")
        await executor.release()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await executor.callCount == 1)
        #expect(!recorder.events.contains { event in
            if case .toolFinished = event { return true }
            if case .finished = event { return true }
            return false
        })
        #expect(!phases.receive(.toolFinished(tool: "read_file", callID: "old-read", result: "late"), for: old))
        #expect(!app.endGeneration(old))
        #expect(phases.turn(for: Self.chat) == replacement)
        #expect(phases.phase(for: Self.chat) == .requesting)
        #expect(app.streamingSessionIDs == [Self.chat])
        #expect(app.environment.console.store.status(sessionID: Self.chat) == "new activity status")
        #expect(app.endGeneration(replacement))
        #expect(!app.isStreaming)
    }

    @Test("Fresh AppState and reopened SQLite repair an abandoned turn and show no live generation")
    func reopeningAnInterruptedSession() throws {
        try #require(TestRunDetector.isRunningTests)
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("turn-lifecycle-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("fixture.sqlite")
        let waiting = SendStatusText.waitingForResponse(modelID: "fixture", providerName: nil)
        let partial = "Partial response: café, ё, and 🧪."

        try writeUnfinishedSnapshot(file: file, waiting: waiting, partial: partial)

        // New connection, new phase owner and new message store. The old
        // phase owner was dropped without running normal turn finalization.
        // This is a component relaunch, not a kill/restart of the .app.
        let database = try openDatabase(file)
        defer { database.db = nil }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: scratch)
        let app = makeApp(bridge: bridge)
        let messages = MessageStore(bridge: bridge)
        messages.loadFromDatabase(sessionId: Self.chat)
        let note = try #require(messages.messages.first { $0.id == "old-wait" })
        let answer = try #require(messages.messages.first { $0.id == "old-partial" })
        #expect(note.content == InterruptedTurnRepairLogic.interruptedNote)
        #expect(answer.content.utf8.elementsEqual(partial.utf8))
        #expect(note.isFinished && !note.isStreaming)
        #expect(answer.isFinished && !answer.isStreaming)
        #expect(!app.isStreaming && !app.isLoading)
        #expect(app.streamingSessionIDs.isEmpty)
        #expect(app.environment.console.store.status(sessionID: Self.chat) == nil)

        let disk = bridge.loadMessagesFull(sessionId: Self.chat)
        let stored = try #require(disk.first { $0.id == note.id })
        let storedAnswer = try #require(disk.first { $0.id == answer.id })
        #expect(stored.isFinished && stored.content == note.content)
        #expect(storedAnswer.isFinished && storedAnswer.content == answer.content)

        let retry = app.beginGeneration(sessionID: Self.chat, assistantID: "fresh-retry")
        #expect(app.isStreaming && app.streamingSessionIDs == [Self.chat])
        #expect(app.endGeneration(retry, phase: .cancelled))
    }

    private func makeApp(bridge: DatabaseBridge) -> AppState {
        let defaults = TestDefaults("turn-lifecycle")
        return AppState(defaults: defaults, databaseBridge: bridge,
                        environment: AppEnvironment(internalModelDefaults: defaults))
    }

    private func openDatabase(_ path: URL) throws -> DatabaseManager {
        let database = DatabaseManager.createInMemory()
        database.db = try .init(path.path)
        return database
    }

    private func writeUnfinishedSnapshot(file: URL, waiting: String, partial: String) throws {
        let template = DatabaseManager.createInMemory()
        let connection = try #require(template.db)
        try connection.run("VACUUM INTO ?", file.path)

        let database = try openDatabase(file)
        defer { database.db = nil }
        let bridge = DatabaseBridge(db: database, projectHomeDirectory: file.deletingLastPathComponent())
        bridge.createSession(id: Self.chat, projectId: ChatSession.standaloneProjectKey,
                             title: "Fixture", directory: "")
        let app = makeApp(bridge: bridge)
        let turn = app.beginGeneration(sessionID: Self.chat, assistantID: "old-partial")
        try #require(app.environment.turnPhases.receive(.text(partial), for: turn))
        app.isLoading = true
        app.environment.console.store.setStatus(sessionID: Self.chat, waiting)
        try #require(app.isStreaming && app.isLoading)
        for (id, body) in [("old-wait", waiting), ("old-partial", partial)] {
            try #require(bridge.saveMessageReportingFailure(
                Message(id: id, role: .assistant, content: body, isStreaming: true,
                        parts: [.text(body)], isFinished: false), sessionId: Self.chat))
        }
        // Intentionally leave this live phase and both rows unfinished.
    }

    private func waitForTool(_ executor: HeldRead) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while await executor.callCount == 0 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(await executor.callCount == 1, "fixture tool never entered its held execution")
    }

    private struct NativeToolFixture: ChatTransport {
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            AsyncThrowingStream { continuation in
                continuation.yield(.requestStarted)
                continuation.yield(.toolCall(NativeToolCall(id: "old-read", name: "read_file", arguments: "{}")))
                continuation.yield(.finish(reason: "tool_calls"))
                continuation.finish()
            }
        }
    }

    private struct AllowFixture: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    private actor HeldRead: TurnToolExecuting {
        private(set) var callCount = 0
        private var released = false
        private var continuation: CheckedContinuation<Void, Never>?

        func execute(_ call: WebToolCall) async -> String {
            callCount += 1
            if !released {
                await withCheckedContinuation { continuation = $0 }
            }
            return "fixture response after cancellation"
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    private final class EventRecorder {
        private let phases: TurnPhaseCenter
        private let turn: TurnPhaseCenter.Turn
        private(set) var events: [TurnEvent] = []

        init(phases: TurnPhaseCenter, turn: TurnPhaseCenter.Turn) {
            self.phases = phases
            self.turn = turn
        }

        func record(_ event: TurnEvent) {
            events.append(event)
            phases.receive(event, for: turn)
        }
    }
}
