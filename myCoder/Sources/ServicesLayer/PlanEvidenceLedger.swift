import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Реестр доказательств работы по пунктам плана (книга, п. 1.5).
///
/// Хост записывает каждый релевантный вызов инструмента и момент перевода
/// пункта в in_progress; чеклист принимает completed только при наличии
/// вызова после этого момента. Ключ — id сессии, записи ограничены по числу.
package final class PlanEvidenceLedger: Sendable {
    package static let shared = PlanEvidenceLedger()
    /// Сколько последних вызовов хранится на сессию.
    package static let maxCallsPerSession = 500
    /// Инструменты, которые не являются работой по пункту плана.
    package static let nonEvidenceTools: Set<String> = [
        "todo_write", "todo_read", "task_create", "task_list", "task_update",
        "ask_user", "skill",
    ]

    private struct Call: Sendable {
        let tool: String
        let at: Date
        let hasScreenshot: Bool
    }

    /// Всё изменяемое состояние под одним `Mutex` (книга, п. 4.2).
    private struct State: Sendable {
        var calls: [String: [Call]] = [:]
        var inProgressAt: [String: [String: Date]] = [:]
        var sessionStart: [String: Date] = [:]
    }

    private let state = Mutex(State())

    package init() {}

    /// - Input: id сессии, инструмент, был ли скриншот, время.
    /// - Output: нет.
    /// - What: копит последние вызовы и заводит начало сессии.
    /// - Dependencies: `Mutex`.
    package func record(sessionID: String, tool: String, hasScreenshot: Bool = false, now: Date = Date()) {
        guard !sessionID.isEmpty else { return }
        state.withLock { state in
            if state.sessionStart[sessionID] == nil { state.sessionStart[sessionID] = now }
            var list = state.calls[sessionID] ?? []
            list.append(Call(tool: tool, at: now, hasScreenshot: hasScreenshot))
            if list.count > Self.maxCallsPerSession {
                list.removeFirst(list.count - Self.maxCallsPerSession)
            }
            state.calls[sessionID] = list
        }
    }

    /// - Input: id сессии, id пункта, время.
    /// - Output: нет.
    /// - What: окно доказательств начинается заново.
    /// - Dependencies: `Mutex`.
    package func markInProgress(sessionID: String, todoID: String, now: Date = Date()) {
        guard !sessionID.isEmpty, !todoID.isEmpty else { return }
        state.withLock { $0.inProgressAt[sessionID, default: [:]][todoID] = now }
    }

    /// - Input: id сессии, id пункта, время.
    /// - Output: нет.
    /// - What: сбрасывает окно, когда пункт вернулся в pending.
    /// - Dependencies: `Mutex`.
    package func clearInProgress(sessionID: String, todoID: String) {
        state.withLock { $0.inProgressAt[sessionID]?[todoID] = nil }
    }

    /// - Input: id сессии, id пункта.
    /// - Output: был ли релевантный вызов после начала окна пункта.
    /// - What: окно — с in_progress, иначе с начала сессии.
    /// - Dependencies: `Mutex`.
    package func hasEvidence(sessionID: String, todoID: String) -> Bool {
        state.withLock { state in
            let since = state.inProgressAt[sessionID]?[todoID] ?? state.sessionStart[sessionID] ?? .distantPast
            return (state.calls[sessionID] ?? []).contains { $0.at >= since }
        }
    }

    /// - Input: id сессии, id пункта.
    /// - Output: был ли `browser_fetch` со скриншотом после начала окна.
    /// - What: для пункта «Browser verification».
    /// - Dependencies: `Mutex`.
    package func hasBrowserScreenshot(sessionID: String, todoID: String) -> Bool {
        state.withLock { state in
            let since = state.inProgressAt[sessionID]?[todoID] ?? state.sessionStart[sessionID] ?? .distantPast
            return (state.calls[sessionID] ?? []).contains {
                $0.tool == "browser_fetch" && $0.hasScreenshot && $0.at >= since
            }
        }
    }

    /// - Input: id сессии (nil — все).
    /// - Output: нет.
    /// - What: забыть записи (тесты или новый чат).
    /// - Dependencies: `Mutex`.
    package func reset(sessionID: String? = nil) {
        state.withLock { state in
            if let sessionID {
                state.calls[sessionID] = nil
                state.inProgressAt[sessionID] = nil
                state.sessionStart[sessionID] = nil
            } else {
                state = State()
            }
        }
    }
}
