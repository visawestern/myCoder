import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Автообновление встроенного кодграфа (owner 2026-12-13): настройка
/// «Индексировать новые папки» сохранялась и нигде не применялась. Теперь,
/// когда файл проекта меняется, встроенный граф кода перечитывает только
/// изменённые файлы. Изменения собираются в пачку: граф обновляется через
/// `debounce` секунд после последнего события, а не на каждое сохранение.
///
/// Книга, п. 4.2: вместо отменяемых `DispatchWorkItem` на очереди каждое
/// планирование получает номер под `Mutex`; отложенный проход выполняется,
/// только если его номер для проекта всё ещё последний. Класс `Sendable`
/// без `@unchecked`.
package final class CodeGraphAutoUpdater: Sendable {
    /// Пауза после последнего изменения перед обновлением графа.
    package static let debounce: TimeInterval = 2

    /// Номера планирований; живёт только внутри `Mutex`.
    private struct Schedule: Sendable {
        var next: UInt64 = 0
        var latest: [String: UInt64] = [:]
    }

    private let enqueue: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
    private let tickets = Mutex(Schedule())
    private let update: @Sendable (String) -> Void

    /// - Input: функция обновления графа проекта (в тестах — подставная).
    /// - Output: экземпляр.
    /// - What: по умолчанию инкрементальный `CodeIndexService.ensureIndexed`
    ///   по сохранённому файловому индексу; ошибка пишется в лог.
    /// - Dependencies: `CodeIndexService`, `ProjectFileIndexStore`.
    package convenience init(
        update: @escaping @Sendable (String) -> Void = { CodeGraphAutoUpdater.updateGraph(projectPath: $0) }
    ) {
        let queue = DispatchQueue(label: "mycoder.codegraph.autoupdate", qos: .utility)
        self.init(enqueue: { delay, operation in
            queue.asyncAfter(deadline: .now() + delay, execute: operation)
        }, update: update)
    }

    /// - Input: executor for delayed work and function that updates the graph.
    /// - Output: updater using the same ticket/coalescing logic.
    /// - What: allows deterministic delivery of queued work in behavioral tests.
    /// - Dependencies: none.
    package init(
        enqueue: @escaping @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void,
        update: @escaping @Sendable (String) -> Void
    ) {
        self.enqueue = enqueue
        self.update = update
    }

    /// - Input: папка проекта.
    /// - Output: нет.
    /// - What: откладывает обновление графа; новое событие того же проекта
    ///   сдвигает его, так что пачка изменений даёт один проход.
    /// - Dependencies: `enqueue`, `tickets` (`Mutex`), `debounce`.
    package func schedule(projectPath: String, delay: TimeInterval = CodeGraphAutoUpdater.debounce) {
        guard !projectPath.isEmpty else { return }
        let ticket = tickets.withLock { state -> UInt64 in
            state.next += 1
            state.latest[projectPath] = state.next
            return state.next
        }
        enqueue(delay) { [weak self] in
            guard let self, self.claim(projectPath: projectPath, ticket: ticket) else { return }
            self.update(projectPath)
        }
    }

    /// - Input: папка проекта и номер отложенного прохода.
    /// - Output: true — проход последний для проекта и снят с учёта.
    /// - What: проверка и снятие номера — одна секция, поэтому из пачки
    ///   событий выполняется ровно один проход.
    /// - Dependencies: `tickets` (`Mutex`).
    private func claim(projectPath: String, ticket: UInt64) -> Bool {
        tickets.withLock { state in
            guard state.latest[projectPath] == ticket else { return false }
            state.latest[projectPath] = nil
            return true
        }
    }

    /// - Input: папка проекта.
    /// - Output: нет.
    /// - What: инкрементальный проход графа: разбираются только файлы с
    ///   новым хэшем, удалённые убираются, связи пересобираются при изменениях.
    /// - Dependencies: `CodeIndexService.ensureIndexed`, `ProjectFileIndexStore`.
    package static func updateGraph(projectPath: String) {
        let records = ProjectFileIndexStore.load(projectPath: projectPath)
        guard !records.isEmpty else { return }
        do {
            let summary = try CodeIndexService.ensureIndexed(projectPath: projectPath, records: records)
            if summary.parsed > 0 || summary.stale > 0 {
                AppLog.append(
                    "🕸 code graph updated: parsed=\(summary.parsed) removed=\(summary.stale)")
            }
        } catch {
            AppLog.append("🕸 code graph update failed: \(error)")
        }
    }
}
