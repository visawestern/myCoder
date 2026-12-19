import Foundation
import Synchronization

/// Время хода по этапам (книга, п. 2.4): каждая секунда хода объясняется
/// строкой консоли. Этапы последовательны, поэтому параллельные инструменты
/// одного ответа считаются одним интервалом, а не суммой.
final class TurnTimeline: Sendable {
    /// Этап хода. Порядок — порядок в итоговой строке.
    enum Stage: CaseIterable, Sendable {
        case background, model, repair, approval, tools

        /// Подпись этапа в консоли.
        var label: String {
            switch self {
            case .background: return "фон"
            case .model: return "модель"
            case .repair: return "ремонт"
            case .approval: return "одобрение"
            case .tools: return "инструменты"
            }
        }
    }

    private let now: @Sendable () -> Date
    private let start: Date
    private let totals = Mutex<[Stage: TimeInterval]>([:])
    /// Начатый, но ещё не закрытый этап: при обрыве хода его время
    /// засчитывается ему же, а не уходит «вне этапов».
    private let open = Mutex<(stage: Stage, begin: Date)?>(nil)

    /// - Input: источник времени (в тестах — виртуальные часы).
    /// - Output: таймлайн, отсчёт хода начат.
    /// - What: запоминает момент старта.
    /// - Dependencies: нет.
    init(now: @escaping @Sendable () -> Date) {
        self.now = now
        self.start = now()
    }

    /// - Input: этап, который начинается.
    /// - Output: момент начала по часам хода.
    /// - What: запоминает открытый этап до `finish`.
    /// - Dependencies: `now`.
    func begin(_ stage: Stage) -> Date {
        let moment = now()
        open.withLock { $0 = (stage, moment) }
        return moment
    }

    /// - Input: этап, момент его начала и номер шага хода.
    /// - Output: строка консоли с длительностью этапа.
    /// - What: прибавляет длительность к итогу этапа.
    /// - Dependencies: `now`, `format`.
    func finish(_ stage: Stage, since begin: Date, step: Int) -> String {
        let seconds = max(0, now().timeIntervalSince(begin))
        totals.withLock { $0[stage, default: 0] += seconds }
        open.withLock { $0 = nil }
        return "⏱ \(stage.label) (шаг \(step)): \(Self.format(seconds)) с"
    }

    /// - Input: как закончился ход (завершён или прерван).
    /// - Output: итоговая строка: полное время, сумма по этапам и остаток
    ///   «вне этапов» — то, что ни один этап не объяснил.
    /// - What: остаток не отрицательный; при последовательных этапах он
    ///   равен накладным расходам движка. Этап, на котором ход оборвался,
    ///   получает время до обрыва и называется в строке.
    /// - Dependencies: `totals`, `open`, `format`.
    func summary(outcome: String) -> String {
        let moment = now()
        let total = max(0, moment.timeIntervalSince(start))
        var snapshot = totals.withLock { $0 }
        let interrupted = open.withLock { slot -> Stage? in
            defer { slot = nil }
            guard let current = slot else { return nil }
            snapshot[current.stage, default: 0] += max(0, moment.timeIntervalSince(current.begin))
            return current.stage
        }
        let parts = Stage.allCases.map { "\($0.label) \(Self.format(snapshot[$0, default: 0]))" }
        let explained = snapshot.values.reduce(0, +)
        let rest = max(0, total - explained)
        let cut = interrupted.map { " · оборван на этапе «\($0.label)»" } ?? ""
        return "⏱ ход \(outcome) за \(Self.format(total)) с: " + parts.joined(separator: " · ")
            + " · вне этапов \(Self.format(rest))" + cut
    }

    /// - Input: секунды.
    /// - Output: строка с двумя знаками после точки.
    /// - What: одинаковый формат во всех строках.
    /// - Dependencies: нет.
    static func format(_ seconds: TimeInterval) -> String {
        String(format: "%.2f", seconds)
    }
}
