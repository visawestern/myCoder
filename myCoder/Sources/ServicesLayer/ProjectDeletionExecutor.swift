import Foundation

import MyCoderCore
import MyCoderStorage
package final class ProjectDeletionCancellation: @unchecked Sendable {

    package init() {}
    private let lock = NSLock()
    private var cancelled = false

    /// - Input: нет.
    /// - Output: нет.
    /// - What: под lock ставит флаг отмены.
    /// - Dependencies: `lock`, `cancelled`.
    package func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    package var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

package final class ProjectDeletionProgress: @unchecked Sendable {
    package init() {}
    package struct Snapshot: Sendable {
        package let completed: Int
        package let total: Int
        package let finished: Bool

        package init(completed: Int, total: Int, finished: Bool) {
            self.completed = completed
            self.total = total
            self.finished = finished
        }
    }

    private let lock = NSLock()
    private var completed = 0
    private var total = 0
    private var finished = false

    /// - Input: выполнено и всего.
    /// - Output: нет.
    /// - What: под lock пишет прогресс.
    /// - Dependencies: `lock`.
    package func update(completed: Int, total: Int) {
        lock.lock()
        self.completed = completed
        self.total = total
        lock.unlock()
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: под lock ставит finished.
    /// - Dependencies: `lock`, `finished`.
    package func finish() {
        lock.lock()
        finished = true
        lock.unlock()
    }

    package var snapshot: Snapshot {
        lock.lock()
        defer { lock.unlock() }
        return Snapshot(completed: completed, total: total, finished: finished)
    }
}

package enum ProjectDeletionExecutor {
    @discardableResult
    /// - Input: путь и fileManager.
    /// - Output: true, если удаление завершилось.
    /// - What: запускает execute и проверяет итог.
    /// - Dependencies: `execute`.
    package static func deleteProjectData(
        projectPath: String,
        fileManager: FileManager = .default
    ) -> Bool {
        if case .completed = execute(projectPath: projectPath, fileManager: fileManager) {
            return true
        }
        return false
    }

    /// - Input: путь, fileManager, проверка отмены, колбэк прогресса.
    /// - Output: итог удаления.
    /// - What: удаляет данные проекта с прогрессом и отменой.
    /// - Dependencies: `removeContents`, `ProjectDeletionOutcomeLogic`.
    package static func execute(
        projectPath: String,
        fileManager: FileManager = .default,
        shouldCancel: () -> Bool = { false },
        onProgress: (Int, Int) -> Void = { _, _ in }
    ) -> ProjectDeletionOutcomeLogic.Outcome {
        guard ProjectDeletionLogic.canDeleteProjectData(at: projectPath) else {
            return .failed("The project path is empty or unsafe.")
        }
        // Только явное удаление данных проекта (этот экран) может убрать
        // старую служебную папку от прежних версий; приложение её больше
        // не создаёт нигде.
        let root = URL(fileURLWithPath: projectPath)
            .appendingPathComponent(".mycoder", isDirectory: true)
            .standardizedFileURL
        let projectRoot = URL(fileURLWithPath: projectPath).standardizedFileURL.path
        guard root.path.hasPrefix(projectRoot + "/") else {
            return .failed("The project data path is outside the selected project.")
        }
        // Директива владельца 2026-12-13: данные проекта живут только в
        // namespace основной базы. Удаляем namespace; если у старого проекта
        // ещё осталась папка `.mycoder`, убираем и её (новых не создаём).
        if ProjectDatabaseManager.hasExistingDatabase(projectPath: projectPath) {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            guard let manager = try? ProjectDatabaseManager.manager(forProjectPath: projectPath),
                  (try? ProjectNamespaceTransfer.dropNamespace(manager)) != nil else {
                return .failed("The project namespace could not be removed from the global database.")
            }
            ProjectFileIndexStore.invalidate(projectPath: projectPath)
        }
        return removeContents(
            of: root,
            fileManager: fileManager,
            shouldCancel: shouldCancel,
            onProgress: onProgress
        )
    }

    /// - Input: корень, fileManager, отмена, прогресс.
    /// - Output: итог удаления содержимого.
    /// - What: обходит и удаляет файлы, считая прогресс и проверяя отмену.
    /// - Dependencies: `FileManager`, `ProjectDeletionOutcomeLogic`.
    private static func removeContents(
        of root: URL,
        fileManager: FileManager,
        shouldCancel: () -> Bool,
        onProgress: (Int, Int) -> Void
    ) -> ProjectDeletionOutcomeLogic.Outcome {
        guard fileManager.fileExists(atPath: root.path) else { return .completed }
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return .failed("The project data directory could not be enumerated.")
        }

        var urls: [URL] = []
        for case let url as URL in enumerator {
            urls.append(url)
        }
        let filesFirst = urls.sorted { lhs, rhs in
            lhs.pathComponents.count > rhs.pathComponents.count
        }
        let total = filesFirst.count
        var completed = 0
        onProgress(completed, total)

        for chunk in ProjectDeletionLogic.chunks(for: filesFirst) {
            if shouldCancel() {
                return .cancelled(completed: completed, total: total)
            }
            for url in chunk {
                if shouldCancel() {
                    return .cancelled(completed: completed, total: total)
                }
                do {
                    try fileManager.removeItem(at: url)
                    completed += 1
                    onProgress(completed, total)
                } catch {
                    return .failed("Could not remove \(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
        }

        do {
            try fileManager.removeItem(at: root)
        } catch {
            return .failed("Could not remove the project data directory: \(error.localizedDescription)")
        }
        guard !fileManager.fileExists(atPath: root.path) else {
            return .failed("The project data directory still exists after deletion.")
        }
        return .completed
    }
}
