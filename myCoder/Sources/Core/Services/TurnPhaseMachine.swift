import Foundation

/// Фаза хода (книга улучшений, п. 4.3): одно явное состояние вместо набора
/// флагов `isStreaming`/`isLoading`/`isGenerating`, которые расходились.
package enum TurnPhase: Equatable, Sendable {
    case idle
    case preparing
    case requesting
    case streaming(lastByteAt: Date?)
    case awaitingApproval(tool: String)
    case executingTool(tool: String)
    case retrying(attempt: Int?, at: Date)
    case finished
    case failed(reason: String)
    case cancelled

    /// - Input: нет.
    /// - Output: короткая подпись для индикатора (nil у терминальных фаз).
    /// - What: индикатор, консоль и статус читают одно состояние.
    /// - Dependencies: `L.t`.
    package var label: String? {
        switch self {
        case .preparing: return L.t("preparing…")
        case .requesting: return L.t("requesting…")
        case .streaming: return L.t("streaming…")
        case .awaitingApproval(let tool): return L.t("waiting for approval: %@", tool)
        case .executingTool(let tool): return L.t("running %@…", tool)
        case .retrying(let attempt, let at):
            if let attempt { return L.t("retrying (attempt %@)…", String(attempt)) }
            return L.t("All models are unavailable, next check at %@", at.formatted(date: .omitted, time: .shortened))
        case .idle, .finished, .failed, .cancelled: return nil
        }
    }

    /// - Input: нет.
    /// - Output: показывать ли индикатор активности.
    /// - What: активны только фазы реальной работы.
    /// - Dependencies: нет.
    package var isActive: Bool {
        switch self {
        case .preparing, .requesting, .streaming, .awaitingApproval, .executingTool, .retrying:
            return true
        case .idle, .finished, .failed, .cancelled:
            return false
        }
    }
}

/// Машина состояний хода: переходы — единственный способ изменить фазу.
/// Недопустимый переход не меняет состояние и возвращает false (тест ловит).
package struct TurnPhaseMachine: Equatable, Sendable {
    package private(set) var phase: TurnPhase = .idle

    package init(phase: TurnPhase = .idle) {
        self.phase = phase
    }

    /// - Input: откуда и куда переходим.
    /// - Output: допустим ли переход.
    /// - What: явная таблица переходов жизненного цикла хода; из терминальных
    ///   фаз можно начать новый ход (preparing) или вернуться в idle.
    /// - Dependencies: нет.
    package static func canMove(from: TurnPhase, to: TurnPhase) -> Bool {
        switch (from, to) {
        case (.idle, .preparing), (.idle, .idle): return true
        // Every target can already be cooling down before the first dispatch.
        case (.preparing, .requesting), (.preparing, .retrying),
             (.preparing, .failed), (.preparing, .cancelled): return true
        case (.requesting, .requesting), (.requesting, .streaming), (.requesting, .retrying),
             (.requesting, .awaitingApproval), (.requesting, .executingTool),
             (.requesting, .failed), (.requesting, .cancelled),
             (.requesting, .finished): return true
        case (.streaming, .requesting), (.streaming, .awaitingApproval), (.streaming, .executingTool),
             (.streaming, .retrying), (.streaming, .finished),
             (.streaming, .failed), (.streaming, .cancelled): return true
        case (.awaitingApproval, .executingTool), (.awaitingApproval, .retrying),
             (.awaitingApproval, .requesting), (.awaitingApproval, .awaitingApproval),
             (.awaitingApproval, .finished), (.awaitingApproval, .cancelled),
             (.awaitingApproval, .failed): return true
        case (.executingTool, .requesting), (.executingTool, .streaming), (.executingTool, .finished),
             (.executingTool, .failed), (.executingTool, .cancelled),
             (.executingTool, .retrying), (.executingTool, .awaitingApproval),
             (.executingTool, .executingTool): return true
        case (.retrying, .requesting), (.retrying, .streaming),
             (.retrying, .cancelled), (.retrying, .failed), (.retrying, .retrying): return true
        case (.finished, .preparing), (.finished, .idle): return true
        case (.failed, .preparing), (.failed, .idle): return true
        case (.cancelled, .preparing), (.cancelled, .idle): return true
        default: return false
        }
    }

    /// - Input: желаемая фаза.
    /// - Output: true, если переход случился.
    /// - What: применяет переход только по таблице; иначе состояние прежнее.
    /// - Dependencies: `canMove(from:to:)`.
    @discardableResult
    package mutating func move(to next: TurnPhase) -> Bool {
        guard Self.canMove(from: phase, to: next) else { return false }
        phase = next
        return true
    }

    /// - Input: момент последнего байта (nil допустим).
    /// - Output: true, если фаза обновилась.
    /// - What: в streaming обновляет часы тишины, из других фаз переводит в
    ///   streaming только по таблице.
    /// - Dependencies: `move(to:)`.
    @discardableResult
    package mutating func noteByte(at date: Date) -> Bool {
        if case .streaming(let last) = phase {
            // Часы тишины только идут вперёд, даже если события пришли не по порядку.
            phase = .streaming(lastByteAt: last.map { max($0, date) } ?? date)
            return true
        }
        return move(to: .streaming(lastByteAt: date))
    }
}
