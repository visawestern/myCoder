import Foundation
import Synchronization
import MyCoderCore

/// Доказательство принадлежит одному открытию пункта. Держим только
/// название, идентификатор и тип успешного вызова, без аргументов и вывода.
/// Один журнал на `AppEnvironment` (книга, п. 3.4).
package final class PlanEvidenceLedger: Sendable {
    package static let maxCallsPerSession = 500

    struct Window: Equatable, Sendable {
        let itemID: String
        let title: String
        let generation = UUID()
    }

    private struct Call: Sendable {
        let generation: UUID
        let tool: String
        let screenshot: Bool
    }

    private struct Session: Sendable {
        var checklistID: String?
        var active: [String: Window] = [:]
        var calls: [Call] = []
    }

    private let sessions = Mutex<[String: Session]>([:])
    /// Сериализуем чтение, проверку и сохранение, в том числе для task_create/update.
    /// Вызовы внешних инструментов выполняются вне этой блокировки.
    private let writes = Mutex<Void>(())

    /// - Input: нет.
    /// - Output: пустой журнал.
    /// - What: свой журнал у каждого `AppEnvironment` и теста.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: синхронная операция со списком задач.
    /// - Output: итог вызова.
    /// - What: не даёт двум правкам записать результаты одного устаревшего чтения.
    /// - Dependencies: Mutex.
    func withChecklistWrite(_ update: () -> String) -> String {
        writes.withLock { _ in update() }
    }

    /// - Input: ключ чата, сохранённые пункты и общая таблица, если она есть.
    /// - Output: нет.
    /// - What: сохраняет окно при повторе того же in_progress. Смена названия,
    ///   удаление и выход из in_progress аннулируют прежние доказательства
    ///   во всех чатах этого проекта. Сами вызовы остаются личными для чата.
    /// - Dependencies: Window, PlanEvidenceItem.
    func synchronize(sessionID: String, items: [PlanEvidenceItem], checklistID: String? = nil) {
        guard !sessionID.isEmpty else { return }
        sessions.withLock { sessions in
            var keys = [sessionID]
            if let checklistID {
                keys += sessions.compactMap { key, session in
                    key != sessionID && session.checklistID == checklistID ? key : nil
                }
            }
            for key in keys {
                var session = sessions[key] ?? Session()
                session.checklistID = checklistID
                var active: [String: Window] = [:]
                for item in items where item.status == "in_progress" {
                    if let current = session.active[item.id], current.title == item.title {
                        active[item.id] = current
                    } else if key == sessionID {
                        active[item.id] = Window(itemID: item.id, title: item.title)
                    }
                }
                let live = Set(active.values.map(\.generation))
                session.active = active
                session.calls.removeAll { !live.contains($0.generation) }
                sessions[key] = active.isEmpty ? nil : session
            }
        }
    }

    /// - Input: ключ чата.
    /// - Output: активные пункты перед началом действия.
    /// - What: работа, начатая до открытия задачи, не может её закрыть.
    /// - Dependencies: Mutex.
    func windows(sessionID: String) -> [Window] {
        sessions.withLock { $0[sessionID].map { Array($0.active.values) } ?? [] }
    }

    /// - Input: сессия, окно выбранного пункта, инструмент и факт снимка.
    /// - Output: нет.
    /// - What: подтверждает только ещё действующее окно и ограничивает историю.
    /// - Dependencies: Mutex.
    func record(sessionID: String, window: Window, tool: String, hasScreenshot: Bool = false) {
        sessions.withLock { sessions in
            guard sessions[sessionID]?.active[window.itemID] == window else { return }
            let call = Call(generation: window.generation, tool: tool,
                            screenshot: tool == "browser_fetch" && hasScreenshot)
            sessions[sessionID]?.calls.append(call)
            if let count = sessions[sessionID]?.calls.count, count > Self.maxCallsPerSession {
                sessions[sessionID]?.calls.removeFirst(count - Self.maxCallsPerSession)
            }
        }
    }

    /// - Input: ключ чата, идентификатор и название пункта, нужен ли снимок.
    /// - Output: есть ли подтверждение для текущего открытия.
    /// - What: ни история чата, ни старый пункт с тем же id доказательством не служат.
    /// - Dependencies: Mutex.
    func hasEvidence(sessionID: String, todoID: String, title: String, screenshot: Bool = false) -> Bool {
        sessions.withLock { sessions in
            guard let session = sessions[sessionID], let window = session.active[todoID],
                  window.title == title else { return false }
            return session.calls.contains {
                $0.generation == window.generation && (!screenshot || $0.screenshot)
            }
        }
    }

    /// - Input: ключ чата, идентификатор и название пункта.
    /// - Output: инструменты, подтвердившие текущее открытие пункта, без
    ///   повторов и в порядке вызова; пусто — подтверждений нет.
    /// - What: то же окно, что и в `hasEvidence`; нужен для строки консоли о
    ///   принятом completed (книга, п. 1.5).
    /// - Dependencies: Mutex.
    func evidenceTools(sessionID: String, todoID: String, title: String) -> [String] {
        sessions.withLock { sessions in
            guard let session = sessions[sessionID], let window = session.active[todoID],
                  window.title == title else { return [] }
            var seen = Set<String>()
            return session.calls.filter { $0.generation == window.generation }
                .map(\.tool).filter { seen.insert($0).inserted }
        }
    }

    /// - Input: ключ чата или nil для всех чатов.
    /// - Output: нет.
    /// - What: очищает активные пункты и историю.
    /// - Dependencies: Mutex.
    package func reset(sessionID: String? = nil) {
        sessions.withLock { sessions in
            if let sessionID { sessions[sessionID] = nil } else { sessions.removeAll() }
        }
    }
}
