import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.2: путь MiMo Serve (сервер сам держит историю сессии) идёт
/// через общий `TurnEngine`. Первый ответ не запрашивается повторно, каждый
/// вызов из текста исполняется один раз, серверу уходит только блок
/// результатов, ошибка отправки и отмена обрывают ход.
@Suite("Ход сессии MiMo Serve через движок (2.2)")
struct SessionLoopTransportTests {
    private final class CountingExecutor: TurnToolExecuting, Sendable {
        let calls = Mutex<[WebToolCall]>([])
        func execute(_ call: WebToolCall) async -> String {
            calls.withLock { $0.append(call) }
            return "ok: \(call.name)"
        }
    }

    private struct AllowAll: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    /// Отправка в сессию сервера: запоминает тексты и отдаёт ответы по очереди.
    private final class SessionServer: Sendable {
        let sent = Mutex<[String]>([])
        let replies: Mutex<[String]>
        init(_ replies: [String]) { self.replies = Mutex(replies) }
        func send(_ text: String) async throws -> String {
            sent.withLock { $0.append(text) }
            return replies.withLock { list in list.count > 1 ? list.removeFirst() : (list.first ?? "") }
        }
    }

    private struct SendFailed: Error {}

    private actor EventLog {
        private(set) var events: [TurnEvent] = []
        func append(_ event: TurnEvent) { events.append(event) }
    }

    private let readBlock = "Читаю.\n```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"a.swift\"}}\n```"

    @Test("Вызов из первого ответа исполняется один раз, серверу уходят только результаты")
    func toolRunsOnceAndOnlyResultsAreSent() async throws {
        let server = SessionServer(["Готово."])
        let executor = CountingExecutor()
        let log = EventLog()
        let engine = TurnEngine(
            transport: SessionLoopTransport(firstResponse: readBlock, send: server.send),
            executor: executor, approvals: AllowAll())
        try await engine.run(TurnRequest(messages: [], model: "mimo", toolMessageStyle: .text)) {
            await log.append($0)
        }
        #expect(executor.calls.withLock { $0.map(\.name) } == ["read_file"])
        let sent = server.sent.withLock { $0 }
        #expect(sent.count == 1)
        #expect(sent.first?.contains("```tool_result") == true)
        #expect(sent.first?.contains("Читаю.") == false, "сервер уже помнит свой ответ — его не повторяем")
        let events = await log.events
        #expect(events.last == .finished(finishReason: "stop"))
    }

    @Test("Ответ без инструментов завершает ход без новых запросов")
    func plainAnswerSendsNothing() async throws {
        let server = SessionServer(["лишнее"])
        let engine = TurnEngine(
            transport: SessionLoopTransport(firstResponse: "Просто ответ.", send: server.send),
            executor: CountingExecutor(), approvals: AllowAll())
        try await engine.run(TurnRequest(messages: [], model: "mimo", toolMessageStyle: .text)) { _ in }
        #expect(server.sent.withLock { $0.isEmpty })
    }

    @Test("Ошибка отправки в сессию обрывает ход и доходит до вызывающего")
    func sendErrorPropagates() async {
        let executor = CountingExecutor()
        let engine = TurnEngine(
            transport: SessionLoopTransport(firstResponse: readBlock, send: { _ in throw SendFailed() }),
            executor: executor, approvals: AllowAll())
        await #expect(throws: SendFailed.self) {
            try await engine.run(TurnRequest(messages: [], model: "mimo", toolMessageStyle: .text)) { _ in }
        }
        #expect(executor.calls.withLock { $0.count } == 1)
    }

    @Test("Отмена задачи останавливает ход сессии")
    func cancellationStopsTurn() async {
        let server = SessionServer([readBlock])
        let executor = CountingExecutor()
        let engine = TurnEngine(
            transport: SessionLoopTransport(firstResponse: readBlock, send: server.send),
            executor: executor, approvals: AllowAll())
        let task = Task {
            // Отмена до старта хода: без гонки с запуском задачи.
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.run(TurnRequest(messages: [], model: "mimo", toolMessageStyle: .text)) { _ in }
        }
        let result = await task.result
        #expect((try? result.get()) == nil)
        #expect(executor.calls.withLock { $0.isEmpty })
        #expect(server.sent.withLock { $0.isEmpty })
    }
}
