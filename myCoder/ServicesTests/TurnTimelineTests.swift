import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.4: каждая секунда хода объяснена строкой консоли. Известные
/// задержки модели, ремонта, одобрения, инструментов и фоновой вставки на
/// виртуальных часах складываются в полное время хода без остатка.
@Suite("Время хода по этапам (2.4)")
struct TurnTimelineTests {
    /// Виртуальные часы: время идёт только когда этап его «тратит».
    private final class VirtualClock: Sendable {
        private let moment = Mutex(Date(timeIntervalSince1970: 1_000))
        var now: Date { moment.withLock { $0 } }
        func spend(_ seconds: TimeInterval) { moment.withLock { $0 += seconds } }
    }

    private final class SlowTransport: ChatTransport, Sendable {
        let clock: VirtualClock
        let replies = Mutex<[String]>(["Сейчас создам файл a.txt.", "Готово."])
        let failAfter: TimeInterval?
        init(clock: VirtualClock, failAfter: TimeInterval? = nil) {
            self.clock = clock
            self.failAfter = failAfter
        }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            if let failAfter {
                clock.spend(failAfter)
                throw CancellationError()
            }
            clock.spend(2)
            let text = replies.withLock { list in list.count > 1 ? list.removeFirst() : (list.first ?? "") }
            return AsyncThrowingStream { continuation in
                continuation.yield(.text(text))
                continuation.yield(.finish(reason: "stop"))
                continuation.finish()
            }
        }
    }

    private final class SlowRepairer: TurnToolCallRepairing, Sendable {
        let clock: VirtualClock
        let calls = Mutex(0)
        init(clock: VirtualClock) { self.clock = clock }
        func repair(response: String, finishReason: String?,
                    conversation: [DirectChatMessage]) async -> (calls: [WebToolCall], timedOut: Bool) {
            let first = calls.withLock { count -> Bool in
                count += 1
                return count == 1
            }
            guard first else { return ([], false) }
            clock.spend(1)
            return ([WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"])], false)
        }
    }

    private final class SlowExecutor: TurnToolExecuting, Sendable {
        let clock: VirtualClock
        init(clock: VirtualClock) { self.clock = clock }
        func execute(_ call: WebToolCall) async -> String {
            clock.spend(0.5)
            return "ok: wrote a.txt"
        }
    }

    private struct SlowApproval: TurnApprovalGate {
        let clock: VirtualClock
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            clock.spend(0.25)
            return .allow
        }
    }

    private actor Recorder {
        private(set) var events: [TurnEvent] = []
        func add(_ event: TurnEvent) { events.append(event) }
    }

    @Test("Сумма этапов равна полному времени хода, итог идёт перед концом хода")
    func stagesExplainWholeTurn() async throws {
        let clock = VirtualClock()
        let engine = TurnEngine(
            transport: SlowTransport(clock: clock), executor: SlowExecutor(clock: clock),
            approvals: SlowApproval(clock: clock), repairer: SlowRepairer(clock: clock),
            now: { clock.now })
        let recorder = Recorder()
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "создай a.txt")],
                        model: "m", toolMessageStyle: .text),
            maxIterations: 4,
            beforeIteration: {
                clock.spend(0.1)
                return .init()
            }) { await recorder.add($0) }
        let events = await recorder.events
        let console = events.compactMap { event -> String? in
            if case .console(let line) = event { return line }
            return nil
        }
        #expect(console.contains("⏱ модель (шаг 1): 2.00 с"))
        #expect(console.contains("⏱ ремонт (шаг 1): 1.00 с"))
        #expect(console.contains("⏱ одобрение (шаг 1): 0.25 с"))
        #expect(console.contains("⏱ инструменты (шаг 1): 0.50 с"))
        #expect(console.contains("⏱ фон (шаг 2): 0.10 с"))
        #expect(console.contains("⏱ модель (шаг 2): 2.00 с"))
        let summary = "⏱ ход завершён за 5.85 с: фон 0.10 · модель 4.00 · ремонт 1.00 · "
            + "одобрение 0.25 · инструменты 0.50 · вне этапов 0.00"
        #expect(console.last == summary, "\(console)")
        #expect(events.last == .finished(finishReason: "stop"))
        let summaryIndex = events.firstIndex(of: .console(summary))
        #expect(summaryIndex == events.count - 2)
    }

    @Test("Прерванный ход: время до обрыва засчитано этапу, на котором он случился")
    func interruptedTurnNamesStage() async {
        let clock = VirtualClock()
        let engine = TurnEngine(
            transport: SlowTransport(clock: clock, failAfter: 3), executor: SlowExecutor(clock: clock),
            approvals: SlowApproval(clock: clock), now: { clock.now })
        let recorder = Recorder()
        await #expect(throws: CancellationError.self) {
            try await engine.run(
                TurnRequest(messages: [DirectChatMessage(role: "user", content: "x")], model: "m"),
                maxIterations: 2) { await recorder.add($0) }
        }
        let events = await recorder.events
        #expect(events.last == .console(
            "⏱ ход прерван за 3.00 с: фон 0.00 · модель 3.00 · ремонт 0.00 · одобрение 0.00 · "
            + "инструменты 0.00 · вне этапов 0.00 · оборван на этапе «модель»"))
    }

    @Test("Ход Direct включает подготовку и вывод результата и публикует один итог")
    func callerTimelineSpansPreparationAndDelivery() async throws {
        let clock = VirtualClock()
        let timing = TurnTimeline(now: { clock.now })
        timing.beginPreparation()
        clock.spend(4)
        let engine = TurnEngine(
            transport: SlowTransport(clock: clock), executor: SlowExecutor(clock: clock),
            approvals: SlowApproval(clock: clock), repairer: SlowRepairer(clock: clock))
        let recorder = Recorder()
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "создай a.txt")],
                        model: "m", toolMessageStyle: .text),
            maxIterations: 4, userTimeline: timing) { await recorder.add($0) }
        let events = await recorder.events
        #expect(events.first == .console("⏱ контекст и подготовка: 4.00 с"))
        #expect(events.last == .finished(finishReason: "stop"))
        #expect(!events.contains {
            if case .console(let line) = $0 { return line.hasPrefix("⏱ ход ") }
            return false
        })
        timing.beginDelivery()
        clock.spend(1)
        #expect(timing.summary(completed: true) ==
            "⏱ ход завершён за 10.75 с: контекст и подготовка 4.00 · фон 0.00 · модель 4.00 · ремонт 1.00 · "
            + "одобрение 0.25 · инструменты 0.50 · запись результата 1.00 · вне этапов 0.00")
        #expect(timing.summary(completed: true) == nil)
    }

    @Test("Stop до отправки и во время модели: каждое время остаётся в своём ходе")
    func callerIsolatesCancellationAndCountsItsPartialInterval() async {
        let clock = VirtualClock()
        let preparing = TurnTimeline(now: { clock.now })
        preparing.beginPreparation()
        clock.spend(1)
        let streaming = TurnTimeline(now: { clock.now })
        streaming.beginPreparation()
        clock.spend(2)
        #expect(preparing.summary(completed: false) ==
            "⏱ ход прерван за 3.00 с: контекст и подготовка 3.00 · фон 0.00 · модель 0.00 · ремонт 0.00 · "
            + "одобрение 0.00 · инструменты 0.00 · вне этапов 0.00 · оборван на этапе «контекст и подготовка»")
        let engine = TurnEngine(
            transport: SlowTransport(clock: clock, failAfter: 3), executor: SlowExecutor(clock: clock),
            approvals: SlowApproval(clock: clock))
        let recorder = Recorder()
        await #expect(throws: CancellationError.self) {
            try await engine.run(
                TurnRequest(messages: [DirectChatMessage(role: "user", content: "x")], model: "m"),
                userTimeline: streaming) { await recorder.add($0) }
        }
        let events = await recorder.events
        #expect(events == [.console("⏱ контекст и подготовка: 2.00 с")])
        streaming.beginDelivery()
        clock.spend(0.5)
        #expect(streaming.summary(completed: false) ==
            "⏱ ход прерван за 5.50 с: контекст и подготовка 2.00 · фон 0.00 · модель 3.00 · ремонт 0.00 · "
            + "одобрение 0.00 · инструменты 0.00 · запись результата 0.50 · вне этапов 0.00 · оборван на этапе «модель»")
        #expect(streaming.summary(completed: false) == nil)
    }

    @Test("One ordinary Direct ledger covers the composer queue, timed repair and Stop",
          arguments: [false, true])
    func directFromQueueThroughRepair(stops: Bool) async throws {
        let clock = VirtualClock()
        let enqueued = TurnTimeline.QueueStart(now: clock.now)
        clock.spend(6)
        let timing = TurnTimeline(queuedSince: enqueued, now: { clock.now })
        timing.beginPreparation()
        clock.spend(4)
        let stats = ToolCallRepairStats()
        let repairCount = Mutex(0)
        let transport = SlowTransport(clock: clock)
        let recorder = Recorder()
        let context = ToolCallRepairContext(
            sessionID: nil, model: "fixture", turnID: "reply", language: .english,
            stats: stats, now: { clock.now }, log: { line in await recorder.add(.console(line)) })
        let repairer = ChatTurnToolCallRepairer { _, _, _ in
            let first = repairCount.withLock { count in count += 1; return count == 1 }
            guard first else { return ([], false) }
            let outcome = await ToolCallRepairTrace.run(
                stage: .internalModel, wantsRepair: true, finishReason: "stop", timeout: 45, context: context
            ) {
                clock.spend(7)
                if stops {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return ToolCallRepairTrace.outcome(for: CancellationError())
                }
                return .timedOut
            }
            return (outcome.calls, outcome == .timedOut)
        }
        let engine = TurnEngine(
            transport: transport, executor: SlowExecutor(clock: clock),
            approvals: SlowApproval(clock: clock), repairer: repairer, now: { clock.now })
        let child = Task {
            try await engine.run(TurnRequest(messages: [], model: "fixture", toolMessageStyle: .text),
                                 userTimeline: timing) { await recorder.add($0) }
        }
        switch await child.result {
        case .success(let completion):
            #expect(!stops && completion == .finalAnswer)
        case .failure(let error):
            #expect(stops && error is CancellationError)
        }
        let events = await recorder.events
        #expect(events.last == (stops ? .console("🛠 repair failed: internal model in 7.0 s: cancelled · "
            + "turns with repair by requested model fixture: 1/1") : .finished(finishReason: "stop")))
        #expect(repairCount.withLock { $0 } == (stops ? 1 : 2))
        timing.beginDelivery()
        clock.spend(stops ? 0.5 : 1)
        let summary = try #require(timing.summary(completed: !stops))
        #expect(summary.contains(stops ? "ход прерван за 19.50" : "ход завершён за 22.00"))
        #expect(summary.contains("ожидание в очереди 6.00 · контекст и подготовка 4.00"))
        #expect(summary.contains(stops ? "модель 2.00 · ремонт 7.00" : "модель 4.00 · ремонт 7.00"))
        #expect(summary.contains(stops ? "запись результата 0.50" : "запись результата 1.00"))
        #expect(summary.contains("вне этапов 0.00"))
        #expect(summary.contains("оборван на этапе «ремонт»") == stops)
        #expect(timing.summary(completed: true) == nil)
    }

}
