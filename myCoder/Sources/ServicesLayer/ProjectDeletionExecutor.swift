import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Флаг отмены удаления проекта под `Mutex` (книга, п. 4.2).
package final class ProjectDeletionCancellation: Sendable {

    package init() {}
    private let cancelled = Mutex(false)

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит флаг отмены под замком.
    /// - Dependencies: `Mutex`.
    package func cancel() {
        cancelled.withLock { $0 = true }
    }

    /// - Input: нет.
    /// - Output: была ли запрошена отмена.
    /// - What: читает флаг под замком.
    /// - Dependencies: `Mutex`.
    package var isCancelled: Bool {
        cancelled.withLock { $0 }
    }
}

/// Прогресс удаления проекта под `Mutex` (книга, п. 4.2): снимок всегда
/// согласован (completed и total пишутся одной операцией).
package final class ProjectDeletionProgress: Sendable {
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

    private let state = Mutex(Snapshot(completed: 0, total: 0, finished: false))

    /// - Input: сколько удалено и сколько всего.
    /// - Output: нет.
    /// - What: обновляет счётчики одной операцией, флаг завершения сохраняет.
    /// - Dependencies: `Mutex`.
    package func update(completed: Int, total: Int) {
        state.withLock { $0 = Snapshot(completed: completed, total: total, finished: $0.finished) }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: помечает удаление завершённым, счётчики сохраняет.
    /// - Dependencies: `Mutex`.
    package func finish() {
        state.withLock { $0 = Snapshot(completed: $0.completed, total: $0.total, finished: true) }
    }

    /// - Input: нет.
    /// - Output: согласованный снимок прогресса.
    /// - What: читает состояние под замком.
    /// - Dependencies: `Mutex`.
    package var snapshot: Snapshot {
        state.withLock { $0 }
    }
}

package enum ProjectDeletionExecutor {
    /// - Input: Target captured before confirmation, its original app database, cancellation and progress.
    /// - Output: Completion, cancellation before commit, or a recoverable failure.
    /// - What: Preserve a locked snapshot and remove only the confirmed registry row and its project data.
    /// - Dependencies: ProjectNamespaceTransfer, ProjectDatabaseManager.
    package static func execute(
        target: ProjectNamespaceTransfer.DeletionTarget,
        database: DatabaseManager,
        shouldCancel: () -> Bool = { false },
        onProgress: (Int, Int) -> Void = { _, _ in }
    ) -> ProjectDeletionOutcomeLogic.Outcome {
        onProgress(0, 1)
        do {
            guard !shouldCancel() else { throw CancellationError() }
            try ProjectNamespaceTransfer.removeConfirmedProject(target, database: database, shouldCancel: shouldCancel)
            if target.hasNamespace {
                ProjectDatabaseManager.evictProject(projectPath: target.backupPath, homeDirectory: target.homeDirectory)
                ProjectFileIndexStore.invalidate(projectPath: target.backupPath)
            }
            onProgress(1, 1)
            return .completed
        } catch is CancellationError {
            return .cancelled(completed: 0, total: 1)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
