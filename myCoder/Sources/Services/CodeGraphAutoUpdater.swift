import Foundation

/// Автообновление встроенного кодграфа (owner 2026-12-13): настройка
/// «Индексировать новые папки» сохранялась и нигде не применялась. Теперь,
/// когда файл проекта меняется, встроенный граф кода перечитывает только
/// изменённые файлы. Изменения собираются в пачку: граф обновляется через
/// `debounce` секунд после последнего события, а не на каждое сохранение.
final class CodeGraphAutoUpdater: @unchecked Sendable {
    static let shared = CodeGraphAutoUpdater()
    /// Пауза после последнего изменения перед обновлением графа.
    static let debounce: TimeInterval = 2

    private let queue = DispatchQueue(label: "mycoder.codegraph.autoupdate", qos: .utility)
    /// Отложенный проход по каждому проекту; доступ только на `queue`.
    private var pending: [String: DispatchWorkItem] = [:]
    private let update: (String) -> Void

    /// - Input: функция обновления графа проекта (в тестах — подставная).
    /// - Output: экземпляр.
    /// - What: по умолчанию инкрементальный `CodeIndexService.ensureIndexed`
    ///   по сохранённому файловому индексу; ошибка пишется в лог.
    /// - Dependencies: `CodeIndexService`, `ProjectFileIndexStore`.
    init(update: @escaping (String) -> Void = CodeGraphAutoUpdater.updateGraph) {
        self.update = update
    }

    /// - Input: папка проекта.
    /// - Output: нет.
    /// - What: откладывает обновление графа; новое событие того же проекта
    ///   сдвигает его, так что пачка изменений даёт один проход.
    /// - Dependencies: `queue`, `debounce`.
    func schedule(projectPath: String, delay: TimeInterval = CodeGraphAutoUpdater.debounce) {
        guard !projectPath.isEmpty else { return }
        queue.async {
            self.pending[projectPath]?.cancel()
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.pending[projectPath] = nil
                self.update(projectPath)
            }
            self.pending[projectPath] = item
            self.queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    /// - Input: папка проекта.
    /// - Output: нет.
    /// - What: инкрементальный проход графа: разбираются только файлы с
    ///   новым хэшем, удалённые убираются, связи пересобираются при изменениях.
    /// - Dependencies: `CodeIndexService.ensureIndexed`, `ProjectFileIndexStore`.
    static func updateGraph(projectPath: String) {
        let records = ProjectFileIndexStore.load(projectPath: projectPath)
        guard !records.isEmpty else { return }
        do {
            let summary = try CodeIndexService.ensureIndexed(projectPath: projectPath, records: records)
            if summary.parsed > 0 || summary.stale > 0 {
                MyCoderAPIServer.appendLog(
                    "🕸 code graph updated: parsed=\(summary.parsed) removed=\(summary.stale)")
            }
        } catch {
            MyCoderAPIServer.appendLog("🕸 code graph update failed: \(error)")
        }
    }
}
