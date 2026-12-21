import Foundation
import Synchronization

/// Время хода по этапам (книга, п. 2.4): каждая секунда хода объясняется
/// строкой консоли. Этапы последовательны, поэтому параллельные инструменты
/// одного ответа считаются одним интервалом, а не суммой.
package final class TurnTimeline: Sendable {
    /// Монотонная отметка предъявления сообщения композитору.
    package struct QueueStart: Sendable {
        fileprivate let instant: Date

        package init(now: Date = TurnTimeline.monotonicNow()) { instant = now }
    }

    /// Этап хода. Порядок — порядок в итоговой строке.
    enum Stage: CaseIterable, Sendable {
        case queue, preparation, background, serverWait, routedWork, model, repair, approval, tools, delivery

        /// Подпись этапа в консоли.
        var label: String {
            switch self {
            case .queue: return "ожидание в очереди"
            case .preparation: return "контекст и подготовка"
            case .background: return "фон"
            case .serverWait: return "ответ и ожидание MiMo"
            case .routedWork: return "выполнение по ролям"
            case .model: return "модель"
            case .repair: return "ремонт"
            case .approval: return "одобрение"
            case .tools: return "инструменты"
            case .delivery: return "запись результата"
            }
        }
    }

    private let now: @Sendable () -> Date
    private let start: Date
    private struct State {
        var totals: [Stage: TimeInterval] = [:]
        var open: (stage: Stage, begin: Date)?
        var interrupted: Stage?
        var ended = false
    }
    private let state: Mutex<State>

    /// - Input: отметка постановки в очередь и источник времени.
    /// - Output: таймлайн с учтённым ожиданием, если ход был отложен.
    /// - What: начинает отсчёт в момент постановки или фактической подготовки.
    /// - Dependencies: TurnTimeline.monotonicNow.
    package init(queuedSince: QueueStart? = nil,
                 now: @escaping @Sendable () -> Date = { TurnTimeline.monotonicNow() }) {
        self.now = now
        let dispatch = now()
        start = min(queuedSince?.instant ?? dispatch, dispatch)
        var initial = State()
        if queuedSince != nil { initial.totals[.queue] = dispatch.timeIntervalSince(start) }
        state = Mutex(initial)
    }

    /// - Input: none. Output: uptime in the date representation used by tests.
    /// - What: keeps elapsed durations independent of calendar clock adjustments.
    /// - Dependencies: ProcessInfo.systemUptime.
    package static func monotonicNow() -> Date {
        Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime)
    }

    /// - Input: none. Output: none.
    /// - What: starts timing before the first asynchronous context operation.
    /// - Dependencies: begin.
    package func beginPreparation() { _ = begin(.preparation) }

    /// - Input: none. Output: none.
    /// - What: times the existing server response or SSE wait before, between or after local rounds.
    /// - Dependencies: begin.
    package func beginServerWait() { _ = begin(.serverWait) }

    /// - Input: none. Output: none.
    /// - What: measures role-graph wall duration separately from individual node intervals.
    /// - Dependencies: begin.
    package func beginRoutedWork() { _ = begin(.routedWork) }

    /// - Input: none. Output: none.
    /// - What: starts elapsed time for committing the result or handling the failure.
    /// - Dependencies: begin.
    package func beginDelivery() { _ = begin(.delivery) }

    /// - Input: этап, который начинается.
    /// - Output: момент начала по часам хода.
    /// - What: запоминает открытый этап до `finish`.
    /// - Dependencies: `now`.
    func begin(_ stage: Stage) -> Date {
        state.withLock { state in
            let moment = now()
            if !state.ended, state.open?.stage != stage {
                _ = Self.close(&state, at: moment)
                state.open = (stage, moment)
            }
            return state.open?.begin ?? moment
        }
    }

    /// - Input: этап, момент его начала и номер шага хода.
    /// - Output: строка консоли с длительностью этапа.
    /// - What: прибавляет длительность к итогу этапа.
    /// - Dependencies: `now`, `format`.
    func finish(_ stage: Stage, since begin: Date, step: Int? = nil) -> String {
        let seconds = state.withLock { state in
            guard let open = state.open, open.stage == stage, open.begin == begin else { return 0.0 }
            return Self.close(&state, at: now()) ?? 0
        }
        let suffix = step.map { " (шаг \($0))" } ?? ""
        return "⏱ \(stage.label)\(suffix): \(Self.format(seconds)) с"
    }

    /// - Input: none. Output: a preparation line if the caller started that stage.
    /// - What: ends the context interval at the same engine dispatch boundary.
    /// - Dependencies: close, format.
    func finishPreparation() -> String? {
        state.withLock { state in
            guard state.open?.stage == .preparation,
                  let seconds = Self.close(&state, at: now()) else { return nil }
            return "⏱ \(Stage.preparation.label): \(Self.format(seconds)) с"
        }
    }

    /// - Input: none. Output: none.
    /// - What: saves the interrupted stage before the caller starts final cleanup.
    /// - Dependencies: close.
    package func markInterruption() {
        state.withLock { state in
            state.interrupted = state.open?.stage ?? state.interrupted
            _ = Self.close(&state, at: now())
        }
    }

    /// - Input: current state and interval end. Output: elapsed seconds or nil.
    /// - What: closes and aggregates an interval under the same lock.
    /// - Dependencies: Date.timeIntervalSince.
    private static func close(_ state: inout State, at end: Date) -> TimeInterval? {
        guard let open = state.open else { return nil }
        let seconds = max(0, end.timeIntervalSince(open.begin))
        state.totals[open.stage, default: 0] += seconds
        state.open = nil
        return seconds
    }

    /// - Input: как закончился ход (завершён или прерван).
    /// - Output: итоговая строка: полное время, сумма по этапам и остаток
    ///   «вне этапов» — то, что ни один этап не объяснил.
    /// - What: остаток не отрицательный; при последовательных этапах он
    ///   равен накладным расходам движка. Этап, на котором ход оборвался,
    ///   получает время до обрыва и называется в строке.
    /// - Dependencies: state, close, format.
    package func summary(completed: Bool) -> String? {
        state.withLock { state in
            guard !state.ended else { return nil }
            let moment = now()
            let openStage = state.open?.stage
            _ = Self.close(&state, at: moment)
            state.ended = true
            let total = max(0, moment.timeIntervalSince(start))
            let parts = Stage.allCases.compactMap { stage -> String? in
                let optionalStages: Set<Stage> = [.queue, .preparation, .serverWait, .routedWork, .delivery]
                if optionalStages.contains(stage), state.totals[stage] == nil { return nil }
                return "\(stage.label) \(Self.format(state.totals[stage, default: 0]))"
            }
            let explained = state.totals.values.reduce(0, +)
            let rest = Self.format(max(0, total - explained))
            let outcome = completed ? "завершён" : "прерван"
            let cutStage = completed ? nil : (state.interrupted ?? openStage)
            let cut = cutStage.map { " · оборван на этапе «\($0.label)»" } ?? ""
            return "⏱ ход \(outcome) за \(Self.format(total)) с: " + parts.joined(separator: " · ")
                + " · вне этапов \(rest)" + cut
        }
    }

    /// - Input: секунды.
    /// - Output: строка с двумя знаками после точки.
    /// - What: одинаковый формат во всех строках.
    /// - Dependencies: нет.
    static func format(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds)
    }
}
