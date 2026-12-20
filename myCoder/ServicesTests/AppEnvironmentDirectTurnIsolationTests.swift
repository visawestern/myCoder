import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderServicesLogging
import MyCoderStorage
import MyCoderTestSupport

/// The production no-panel Direct runner must work in two environments even
/// when chat, provider and model IDs are identical. The transport fixture
/// consumes the real quota and records in the real console before holding
/// each stream. This exercises the Direct engine, not the HTTP transport.
@MainActor
@Suite("3.4 · Независимые окружения на штатном пути Direct без панели", .timeLimit(.minutes(1)))
struct AppEnvironmentDirectTurnIsolationTests {
    nonisolated private static let chat = "same-chat"
    nonisolated private static let model = "same-model"
    nonisolated private static let provider = "same-provider"
    nonisolated private static let quotaTime = Date(timeIntervalSince1970: 1_700_000_000)

    @MainActor
    private struct Scope {
        let label: String
        let environment: AppEnvironment
        let database: DatabaseBridge
        let stream: AsyncThrowingStream<TransportEvent, Error>
        let producer: AsyncThrowingStream<TransportEvent, Error>.Continuation

        var turns: HeadlessDirectTurns { environment.headlessTurns }
        var phases: TurnPhaseCenter { environment.turnPhases }

        init(label: String, home: URL) throws {
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            self.label = label
            let console = ChatConsole(store: GenerationLogStore(), fileSink: .appLogs(homeDirectory: home))
            environment = AppEnvironment(console: console, internalModelDefaults: TestDefaults("direct-scope-" + label))
            database = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
            let project = ChatSession.normalizedPath(home.path)
            database.upsertProject(id: project, name: label, path: project)
            database.createSession(id: chat, projectId: project, title: label, directory: project)
            (stream, producer) = AsyncThrowingStream.makeStream()
        }

        func start() -> HeadlessDirectTurns.Receipt? {
            turns.start(sessionID: chat, model: model, message: "question-\(label)",
                        systemPrompt: nil, bridge: database, phases: phases) { _ in
                HeldTransport(label: label, console: environment.console, gate: environment.quotaGate,
                              events: stream, producer: producer)
            }
        }

        func registerApproval(assistantID: String) {
            // Headless requests cannot show interactive tool prompts. Add a
            // pending entry alongside the headless turn to exercise the real
            // approval-center cancellation against the same chat/call IDs.
            environment.approvals.register(
                PendingToolApproval(id: "same-approval", callID: "same-call", tool: "write_file",
                                    message: "synthetic approval", createdAt: quotaTime),
                sessionID: chat, assistantID: assistantID)
        }
    }

    private struct HeldTransport: ChatTransport {
        let label: String
        let console: ChatConsole
        let gate: QuotaGate
        let events: AsyncThrowingStream<TransportEvent, Error>
        let producer: AsyncThrowingStream<TransportEvent, Error>.Continuation

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            #expect(request.tools == nil)
            #expect(request.messages.map(\.content) == ["history-\(label)", "question-\(label)"])
            try await Self.reserveQuota(gate, at: quotaTime)
            await console.record(chat, "dispatch-\(label)")
            producer.yield(.requestStarted)
            return events
        }

        static func reserveQuota(_ gate: QuotaGate, at date: Date) async throws {
            let limit = QuotaGate.Limits(provider: .init(requestLimit: 1, tokenQuota: 0))
            try await gate.acquire(providerID: provider, model: model, apiKey: nil,
                                   limits: limit, tokenEstimate: 1, now: date)
        }
    }

    @Test("Стоп, квота и журналы A не трогают ход B с теми же ID")
    func sameIdentityInTwoEnvironments() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("direct-scopes-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try Scope(label: "A", home: root.appendingPathComponent("a"))
        let b = try Scope(label: "B", home: root.appendingPathComponent("b"))
        for scope in [a, b] {
            try #require(scope.database.saveMessageReportingFailure(
                Message(role: .assistant, content: "history-\(scope.label)", isFinished: true), sessionId: Self.chat))
        }
        defer {
            for scope in [a, b] {
                scope.turns.stop(Self.chat)
                scope.producer.finish()
            }
        }

        let first = try #require(a.start())
        let second = try #require(b.start())
        a.registerApproval(assistantID: first.assistantID)
        b.registerApproval(assistantID: second.assistantID)
        try await waitFor("both streams at the dispatch barrier") {
            a.phases.phase(for: Self.chat) == .requesting && b.phases.phase(for: Self.chat) == .requesting
        }
        for scope in [a, b] {
            // Each transport used the sole slot in its own window. With a
            // shared quota gate B could not have reached the dispatch barrier.
            await #expect(throws: QuotaGate.Error.self) {
                try await HeldTransport.reserveQuota(scope.environment.quotaGate, at: Self.quotaTime)
            }
        }

        try #require(a.environment.approvals.assistantID(for: "same-approval") == first.assistantID)
        try #require(a.turns.stop(Self.chat))
        a.environment.approvals.cancelPending(in: Self.chat)
        try await waitFor("only A stopped") { !a.turns.isRunning(Self.chat) }
        #expect(a.phases.phase(for: Self.chat) == .cancelled)
        #expect(first.error == "Turn cancelled")
        #expect(a.environment.approvals.pendingApprovals(in: Self.chat).isEmpty)
        #expect(b.turns.isRunning(Self.chat))
        #expect(b.phases.phase(for: Self.chat) == .requesting)
        try #require(b.environment.approvals.assistantID(for: "same-approval") == second.assistantID)
        b.environment.approvals.resolve(id: "same-approval", approved: true)
        #expect(b.environment.approvals.pendingApprovals(in: Self.chat).isEmpty)

        b.producer.yield(.text("answer-B"))
        b.producer.yield(.finish(reason: "stop"))
        b.producer.finish()
        try await waitFor("B finished normally") { !b.turns.isRunning(Self.chat) }
        #expect(second.error == nil)
        #expect(b.phases.phase(for: Self.chat) == .finished)
        try verify(scope: a, receipt: first, reply: "Turn cancelled")
        try verify(scope: b, receipt: second, reply: "answer-B")
    }

    private func waitFor(_ detail: String, condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(condition(), "Timed out: \(detail)")
    }

    private func verify(scope: Scope, receipt: HeadlessDirectTurns.Receipt, reply: String) throws {
        let messages = scope.database.loadMessagesFull(sessionId: Self.chat)
        #expect(messages.map(\.content) == ["history-\(scope.label)", "question-\(scope.label)", reply])
        #expect(messages.last?.id == receipt.assistantID)
        #expect(scope.environment.console.store.entries(sessionID: Self.chat).map(\.text) == ["dispatch-\(scope.label)"])
        let logURL = try #require(scope.environment.console.logURL(sessionID: Self.chat))
        let log = try String(contentsOf: logURL, encoding: .utf8)
        #expect(log.split(separator: "\n").count == 1)
        #expect(log.contains("dispatch-\(scope.label)"))
    }
}
