import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.2: ход внешнего агента (ACP, `opencode serve`) идёт через
/// общий `TurnEngine`. Агент сам исполняет инструменты, поэтому: ровно один
/// запрос, блок вызова в его ответе локально не исполняется, подсказки и
/// ремонт приложения не запускают второй запрос, ошибка и отмена доходят
/// до вызывающего.
@Suite("Ход внешнего агента через движок (2.2)")
struct ExternalAgentTransportTests {
    private final class CountingExecutor: TurnToolExecuting, Sendable {
        let calls = Mutex<[WebToolCall]>([])
        func execute(_ call: WebToolCall) async -> String {
            calls.withLock { $0.append(call) }
            return "ok"
        }
    }

    private struct AllowAll: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    /// Агент: считает запросы и отдаёт заданный ответ.
    private final class Agent: Sendable {
        let requests = Mutex(0)
        let reply: ExternalAgentReply
        init(_ reply: ExternalAgentReply) { self.reply = reply }
        func fetch() async throws -> ExternalAgentReply {
            requests.withLock { $0 += 1 }
            return reply
        }
    }

    private struct AgentFailed: Error {}

    private actor EventLog {
        private(set) var events: [TurnEvent] = []
        func append(_ event: TurnEvent) { events.append(event) }
    }

    /// Прогон хода с тем же пределом шагов, что у UI-обёртки.
    private func run(_ agent: Agent, executor: CountingExecutor = CountingExecutor(),
                     log: EventLog = EventLog()) async throws {
        let engine = TurnEngine(transport: ExternalAgentTransport(fetch: agent.fetch),
                                executor: executor, approvals: AllowAll())
        try await engine.run(TurnRequest(messages: [], model: "agent", toolMessageStyle: .text),
                             maxIterations: ExternalAgentTransport.maxIterations) { await log.append($0) }
    }

    @Test("Один запрос: текст, учёт токенов и конец хода")
    func singleRequestCarriesTextAndUsage() async throws {
        let usage = UsageCapture(promptTokens: 10, completionTokens: 5, modelID: "agent", providerID: "acp")
        let agent = Agent(ExternalAgentReply(text: "Готово.", reasoning: "думаю", usage: usage))
        let log = EventLog()
        try await run(agent, log: log)
        #expect(agent.requests.withLock { $0 } == 1)
        let events = await log.events
        #expect(events.contains(.text("Готово.")))
        #expect(events.contains(.usage(usage)))
        #expect(!events.contains { if case .reasoning = $0 { return true }; return false },
                "reasoning агента идёт итоговым полем, не порциями")
        #expect(events.last == .finished(finishReason: "stop"))
    }

    @Test("Блок вызова в ответе агента локально не исполняется")
    func toolBlockInReplyIsNotExecuted() async throws {
        let block = "```tool\n{\"name\":\"write_file\",\"args\":{\"path\":\"a.swift\",\"content\":\"x\"}}\n```"
        let agent = Agent(ExternalAgentReply(text: block))
        let executor = CountingExecutor()
        try await run(agent, executor: executor)
        #expect(executor.calls.withLock { $0.isEmpty })
        #expect(agent.requests.withLock { $0 } == 1)
    }

    @Test("Объявленное действие без вызова не порождает второй запрос")
    func danglingIntentDoesNotResend() async throws {
        let agent = Agent(ExternalAgentReply(text: "Let me check the resource counters in the JS."))
        try await run(agent)
        #expect(agent.requests.withLock { $0 } == 1)
    }

    @Test("Ошибка агента доходит до вызывающего")
    func agentErrorPropagates() async {
        let engine = TurnEngine(
            transport: ExternalAgentTransport(fetch: { throw AgentFailed() }),
            executor: CountingExecutor(), approvals: AllowAll())
        await #expect(throws: AgentFailed.self) {
            try await engine.run(TurnRequest(messages: [], model: "agent"),
                                 maxIterations: ExternalAgentTransport.maxIterations) { _ in }
        }
    }

    @Test("Отменённый ход не запрашивает агента")
    func cancelledTurnDoesNotFetch() async {
        let agent = Agent(ExternalAgentReply(text: "Готово."))
        let engine = TurnEngine(transport: ExternalAgentTransport(fetch: agent.fetch),
                                executor: CountingExecutor(), approvals: AllowAll())
        let task = Task {
            // Отмена до старта хода: без гонки с запуском задачи.
            withUnsafeCurrentTask { $0?.cancel() }
            try await engine.run(TurnRequest(messages: [], model: "agent"),
                                 maxIterations: ExternalAgentTransport.maxIterations) { _ in }
        }
        let result = await task.result
        #expect((try? result.get()) == nil)
        #expect(agent.requests.withLock { $0 } == 0)
    }
}
