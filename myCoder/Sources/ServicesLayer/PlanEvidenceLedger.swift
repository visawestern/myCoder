import Foundation

import MyCoderCore
import MyCoderStorage
/// Реестр доказательств работы по пунктам плана (книга, п. 1.5).
///
/// Хост записывает каждый релевантный вызов инструмента и момент перевода
/// пункта в in_progress; чеклист принимает completed только при наличии
/// вызова после этого момента. Ключ — id сессии, записи ограничены по числу.
package final class PlanEvidenceLedger: @unchecked Sendable {
    package static let shared = PlanEvidenceLedger()
    /// Сколько последних вызовов хранится на сессию.
    package static let maxCallsPerSession = 500
    /// Инструменты, которые не являются работой по пункту плана.
    package static let nonEvidenceTools: Set<String> = [
        "todo_write", "todo_read", "task_create", "task_list", "task_update",
        "ask_user", "skill",
    ]

    private struct Call {
        let tool: String
        let at: Date
        let hasScreenshot: Bool
    }

    private let lock = NSLock()
    private var calls: [String: [Call]] = [:]
    private var inProgressAt: [String: [String: Date]] = [:]
    private var sessionStart: [String: Date] = [:]

    package init() {}

    /// - Input: id сессии, инструмент, был ли скриншот, время.
    /// - Output: нет.
    /// - What: копит последние вызовы и заводит начало сессии.
    /// - Dependencies: `NSLock`.
    package func record(sessionID: String, tool: String, hasScreenshot: Bool = false, now: Date = Date()) {
        guard !sessionID.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if sessionStart[sessionID] == nil { sessionStart[sessionID] = now }
        var list = calls[sessionID] ?? []
        list.append(Call(tool: tool, at: now, hasScreenshot: hasScreenshot))
        if list.count > Self.maxCallsPerSession {
            list.removeFirst(list.count - Self.maxCallsPerSession)
        }
        calls[sessionID] = list
    }

    /// - Input: id сессии, id пункта, время.
    /// - Output: нет.
    /// - What: окно доказательств начинается заново.
    /// - Dependencies: `NSLock`.
    package func markInProgress(sessionID: String, todoID: String, now: Date = Date()) {
        guard !sessionID.isEmpty, !todoID.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        inProgressAt[sessionID, default: [:]][todoID] = now
    }

    /// - Input: id сессии, id пункта, время.
    /// - Output: нет.
    /// - What: сбрасывает окно, когда пункт вернулся в pending.
    /// - Dependencies: `NSLock`.
    package func clearInProgress(sessionID: String, todoID: String) {
        lock.lock(); defer { lock.unlock() }
        inProgressAt[sessionID]?[todoID] = nil
    }

    /// - Input: id сессии, id пункта.
    /// - Output: был ли релевантный вызов после начала окна пункта.
    /// - What: окно — с in_progress, иначе с начала сессии.
    /// - Dependencies: `NSLock`.
    package func hasEvidence(sessionID: String, todoID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let since = inProgressAt[sessionID]?[todoID] ?? sessionStart[sessionID] ?? .distantPast
        return (calls[sessionID] ?? []).contains { $0.at >= since }
    }

    /// - Input: id сессии, id пункта.
    /// - Output: был ли `browser_fetch` со скриншотом после начала окна.
    /// - What: для пункта «Browser verification».
    /// - Dependencies: `NSLock`.
    package func hasBrowserScreenshot(sessionID: String, todoID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let since = inProgressAt[sessionID]?[todoID] ?? sessionStart[sessionID] ?? .distantPast
        return (calls[sessionID] ?? []).contains { $0.tool == "browser_fetch" && $0.hasScreenshot && $0.at >= since }
    }

    /// - Input: id сессии (nil — все).
    /// - Output: нет.
    /// - What: забыть записи (тесты или новый чат).
    /// - Dependencies: `NSLock`.
    package func reset(sessionID: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if let sessionID {
            calls[sessionID] = nil
            inProgressAt[sessionID] = nil
            sessionStart[sessionID] = nil
        } else {
            calls.removeAll()
            inProgressAt.removeAll()
            sessionStart.removeAll()
        }
    }
}
