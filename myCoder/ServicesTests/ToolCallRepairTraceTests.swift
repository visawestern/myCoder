import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 2.4: ремонт вызовов внутренней моделью и ролью
/// «Tool calls» больше не скрывает задержки. Каждый ремонт — строки консоли
/// на старт и итог с длительностью; ответ, оборванный лимитом вывода, не
/// ремонтируется; таймаут ремонта продолжает ход с подсказкой модели.
///
/// Входы: битые блоки вызова, подставные модели ремонта и часы. Сети нет,
/// ожидания нет: время идёт по подставным часам.
@Suite("Tool-call repair — console lines, no repair on output-limit cut, timeout hint")
struct ToolCallRepairTraceTests {

    /// Блок, который детерминированный разбор не понимает.
    private let brokenBlock = "```tool\n{\"input\":\"list_dir\",\"params\":{\"path\":\".\"}}\n```"

    /// Строки консоли из ремонта.
    private actor LineSink {
        private(set) var lines: [String] = []

        /// - Input: строка. - Output: none.
        /// - What: копит строки консоли в порядке прихода.
        /// - Dependencies: нет.
        func append(_ line: String) { lines.append(line) }
    }

    /// Подставные часы: каждое чтение сдвигает время на `step` секунд.
    private final class SteppingClock: Sendable {
        private let current = Mutex(Date(timeIntervalSince1970: 1_000))
        private let step: TimeInterval

        init(step: TimeInterval) { self.step = step }

        /// - Input: none. - Output: текущее подставное время.
        /// - What: возвращает время и сдвигает его на шаг.
        /// - Dependencies: нет.
        func now() -> Date {
            current.withLock { instant in
                defer { instant = instant.addingTimeInterval(step) }
                return instant
            }
        }
    }

    /// - Input: приёмник строк, часы, счётчик, ход. - Output: окружение ремонта.
    /// - What: английские строки, чтобы проверка не зависела от языка интерфейса.
    /// - Dependencies: `ToolCallRepairContext`.
    private func context(sink: LineSink,
                         clock: SteppingClock = SteppingClock(step: 2),
                         stats: ToolCallRepairStats = ToolCallRepairStats(),
                         turnID: String = "turn-1") -> ToolCallRepairContext {
        ToolCallRepairContext(
            sessionID: nil, model: "qwen-test", turnID: turnID, language: .english,
            stats: stats, now: { clock.now() }, log: { line in await sink.append(line) })
    }

    @Test("Truncated block + finish_reason length → the internal-model repair is not called")
    func truncatedBlockWithLengthSkipsRepair() async {
        let sink = LineSink()
        var modelCalled = false
        let outcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: brokenBlock, finishReason: "length", context: context(sink: sink)
        ) { _ in
            modelCalled = true
            return "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        }
        #expect(!modelCalled)
        #expect(outcome == .skippedCutByOutputLimit)
        let lines = await sink.lines
        #expect(lines.count == 1)
        #expect(lines.first?.contains("repair skipped") == true)
        #expect(lines.first?.contains("output limit") == true)
    }

    @Test("No finish_reason: neither model invents missing file content for an unfinished JSON block")
    func unfinishedJSONWithoutFinishIsNeverRepaired() async {
        let response = "```tool\n" + #"{"input":"write_file","params":{"path":"test","content":"cut"# + "\n```"
        var called = false
        let outcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: response, finishReason: nil, context: context(sink: LineSink())
        ) { _ in
            called = true
            return ""
        }
        #expect(!called)
        #expect(outcome.calls.isEmpty)
        #expect(!ToolCallRoleClient.shouldAsk(response: response))
    }

    @Test("A repair model cannot return a write with an unfinished JSON object")
    func unfinishedRepairOutputIsRejected() async {
        let repaired = await WebToolCallRepairLogic.tryRepair(responseText: brokenBlock) { _ in
            "```tool\n" + #"{"name":"write_file","args":{"path":"test","content":"cut"}"# + "\n```"
        }
        #expect(repaired == nil)
    }

    @Test("max_tokens is the same cut: the Tool calls role is not called either")
    func roleRepairSkippedOnOutputLimit() async {
        let sink = LineSink()
        var roleCalled = false
        let outcome = await ToolCallRepairTrace.run(
            stage: .toolCallRole, wantsRepair: true, finishReason: "MAX_TOKENS",
            timeout: ToolCallRoleClient.requestTimeout, context: context(sink: sink)
        ) {
            roleCalled = true
            return .noCalls
        }
        #expect(!roleCalled)
        #expect(outcome == .skippedCutByOutputLimit)
    }

    @Test("Repair timeout → .timedOut, console says 'repair timeout 45 s', the turn gets a hint")
    func timeoutLogsAndContinuesWithHint() async {
        let sink = LineSink()
        let outcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: brokenBlock, finishReason: "stop", context: context(sink: sink)
        ) { _ in
            throw URLError(.timedOut)
        }
        #expect(outcome == .timedOut)
        #expect(outcome.calls.isEmpty)
        let lines = await sink.lines
        #expect(lines.count == 2)
        #expect(lines.first?.contains("repair started") == true)
        #expect(lines.last?.contains("repair timeout 45 s") == true)
        #expect(lines.last?.contains("the turn continues") == true)
        // Без подсказки о битом блоке ход всё равно продолжается.
        let hint = ToolCallRepairTrace.continuationHint(repairTimedOut: true, malformedFeedback: nil)
        #expect(hint == ToolCallRepairTrace.timeoutHint)
        // Подсказка о битом блоке точнее — она и уходит модели.
        #expect(ToolCallRepairTrace.continuationHint(repairTimedOut: true, malformedFeedback: "fix") == "fix")
        // Без таймаута и без битого блока подсказки нет: ход идёт как раньше.
        #expect(ToolCallRepairTrace.continuationHint(repairTimedOut: false, malformedFeedback: nil) == nil)
    }

    @Test("Successful repair logs start, result and duration from the injected clock")
    func successLogsDurationAndCount() async {
        let sink = LineSink()
        let outcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: brokenBlock, finishReason: nil,
            context: context(sink: sink, clock: SteppingClock(step: 3))
        ) { _ in
            "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        }
        #expect(outcome.calls.map(\.name) == ["list_dir"])
        let lines = await sink.lines
        #expect(lines.count == 2)
        #expect(lines.last?.contains("repair done: internal model → 1 call(s) in 3.0 s") == true)
        #expect(lines.last?.contains("turns with repair by requested model qwen-test: 1") == true)
    }

    @Test("Plain prose and already parsed calls: no repair, no console line")
    func nothingToRepairIsSilent() async {
        let sink = LineSink()
        var modelCalled = false
        let good = "```tool\n{\"name\": \"list_dir\", \"args\": {\"path\": \".\"}}\n```"
        for text in [good, "Просто ответ без вызова."] {
            let outcome = await WebToolCallRepairLogic.tracedRepair(
                responseText: text, finishReason: "length", context: context(sink: sink)
            ) { _ in
                modelCalled = true
                return ""
            }
            #expect(outcome == .notNeeded)
        }
        #expect(!modelCalled)
        #expect(await sink.lines.isEmpty)
    }

    @Test("Model error and empty answer are logged, not hidden")
    func failureAndNoCallsAreLogged() async {
        struct Boom: LocalizedError { var errorDescription: String? { "boom" } }
        let sink = LineSink()
        let failed = await WebToolCallRepairLogic.tracedRepair(
            responseText: brokenBlock, finishReason: nil, context: context(sink: sink)
        ) { _ in throw Boom() }
        #expect(failed == .failed("boom"))
        let empty = await WebToolCallRepairLogic.tracedRepair(
            responseText: brokenBlock, finishReason: nil, context: context(sink: sink)
        ) { _ in "NONE" }
        #expect(empty == .noCalls)
        let lines = await sink.lines
        #expect(lines.count == 4)
        #expect(lines[1].contains("repair failed: internal model") && lines[1].contains("boom"))
        #expect(lines[3].contains("no calls"))
        #expect(failed.failureSummary == "boom")
        #expect(empty.failureSummary == "no tool call returned")
    }

    @Test("Per-model counter counts turns, not repairs")
    func counterCountsTurnsPerModel() async {
        let stats = ToolCallRepairStats()
        #expect(await stats.recordRepair(model: "a", turnID: "t1") == 1)
        #expect(await stats.recordRepair(model: "a", turnID: "t1") == 1)
        #expect(await stats.recordRepair(model: "a", turnID: "t2") == 2)
        #expect(await stats.recordRepair(model: "b", turnID: "t1") == 1)
        #expect(await stats.turnsWithRepair(model: "a") == 2)
        #expect(await stats.turnsWithRepair(model: "c") == 0)
    }

    @Test("Timeout detection understands URLError and its NSError form")
    func timeoutDetection() {
        #expect(ToolCallRepairTrace.isTimeout(URLError(.timedOut)))
        #expect(ToolCallRepairTrace.isTimeout(NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)))
        #expect(!ToolCallRepairTrace.isTimeout(URLError(.notConnectedToInternet)))
        #expect(ToolCallRepairTrace.outcome(for: CancellationError()) == .failed("cancelled"))
        #expect(ToolCallRepairTrace.outcome(for: ToolCallRoleClient.HTTPStatusError(status: 429)) == .failed("HTTP 429"))
    }

    @Test("Decision: only a wanted repair of a reply not cut by the limit reaches the model")
    func decisionTable() {
        #expect(ToolCallRepairTrace.decision(wantsRepair: false, finishReason: "length") == .notNeeded)
        #expect(ToolCallRepairTrace.decision(wantsRepair: true, finishReason: "length") == .skipCutByOutputLimit)
        #expect(ToolCallRepairTrace.decision(wantsRepair: true, finishReason: "max_output_tokens") == .skipCutByOutputLimit)
        #expect(ToolCallRepairTrace.decision(wantsRepair: true, finishReason: "stop") == .attempt)
        #expect(ToolCallRepairTrace.decision(wantsRepair: true, finishReason: nil) == .attempt)
    }

    @Test("Console lines are translated to Russian")
    func russianLines() {
        let line = ToolCallRepairTrace.resultLine(
            stage: .toolCallRole, outcome: .timedOut, duration: 60.4,
            timeout: ToolCallRoleClient.requestTimeout, model: "m", turnsWithRepair: 3, language: .russian)
        #expect(line.contains("таймаут ремонта 60 с"))
        #expect(line.contains("роль «Tool calls»"))
        #expect(line.contains("ходов с ремонтом по исходной модели m: 3"))
        let skip = ToolCallRepairTrace.skipLine(stage: .internalModel, language: .russian)
        #expect(skip.contains("ремонт пропущен: внутренняя модель"))
    }
}
