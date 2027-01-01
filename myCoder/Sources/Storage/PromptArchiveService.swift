import Foundation
import Synchronization
import SQLite
import MyCoderCore

/// Доступ к архиву промптов Claude Code для ходов модели.
///
/// Один общий импорт в начале работы приложения (идемпотентный, в фоне):
/// снапшот из бандла → таблицы в общей базе `mycoder.db`. Ход без импорта
/// просто идёт без блока архива — отправка никогда не блокируется и не падает.
///
/// Отбор делает `PromptArchiveSelector`: белый список 26 проверенных
/// фрагментов (`PromptArchiveReview`), бюджет на ход — 4 фрагмента / 3,2 КБ,
/// внутри — приоритет: выбор внутренней модели → модули решения → продолжение.
package final class PromptArchiveService: Sendable {
    /// Состояние импорта под Mutex (книга, п. 4.2) вместо NSLock/@unchecked.
    private struct ImportState {
        var finished = false
        var error: String?
    }
    private let importState = Mutex(ImportState())
    private let ownedDatabase: DatabaseManager?
    private var database: DatabaseManager { ownedDatabase ?? .shared }

    /// Id схемы менеджера БД, в котором живут таблицы архива (v7).
    package static let schemaVersion = 7

    /// - Input: explicit workspace database, or nil for the normal lazy shared service.
    /// - Output: uninitialized archive service belonging to that database.
    /// - What: never consult the process-wide database when an owner was injected.
    /// - Dependencies: DatabaseManager and the workspace service instance.
    package init(database: DatabaseManager? = nil) { ownedDatabase = database }

    /// - Input: the exact database of the requesting workspace environment.
    /// - Output: true only for the same explicitly retained manager.
    /// - What: an unbound or foreign archive never becomes that environment's owner.
    /// - Dependencies: object identity without resolving or touching the shared database.
    package func hasExplicitDatabaseOwner(_ expected: DatabaseManager) -> Bool {
        ownedDatabase === expected
    }

    /// - Input: нет.
    /// - Output: нет — заполняет `importFinished`/`importError` и пишет лог.
    /// - What: импорт при старте (из фона); после успешного импорта повторные
    ///   вызовы — no-op. Ошибка запоминается до успешного повтора.
    /// - Dependencies: `PromptArchiveBundle`, `PromptArchiveStore`,
    ///   bound workspace database and `importState`.
    package func preloadIfNeeded() {
        importState.withLock { state in
            guard !state.finished else { return }
            do {
                let snapshot = try PromptArchiveBundle.load()
                guard let connection = database.db else {
                    state.error = "database is not available"
                    return
                }
                let result = try PromptArchiveStore.importSnapshot(snapshot, into: connection)
                state.error = nil
                state.finished = true
                switch result {
                case .imported(let count):
                    AppLog.append("📚 Prompt archive imported: \(count) fragments (commit \(snapshot.manifest.commit.prefix(12)))")
                case .upToDate:
                    AppLog.append("📚 Prompt archive is up to date (\(snapshot.fragments.count) fragments)")
                }
            } catch {
                state.error = String(describing: error)
                AppLog.append("⚠️ Prompt archive import failed: \(error)")
            }
        }
    }

    /// Готов ли архив к выбору (для API и диагностики).
    package var isReady: Bool {
        importState.withLock { $0.finished }
    }

    package var statusDetail: String {
        importState.withLock { state in
            if state.finished { return "ready" }
            return state.error.map { "unavailable: \($0)" } ?? "not imported yet"
        }
    }

    /// Выбор фрагментов для этого хода; nil — ход идёт без блока архива.
    ///
    /// - Input: `decision` — harness решения; `message` — текст хода;
    ///   `isContinuation` — «продолжай»-подобный ход; `isGoalTurn` — ход
    ///   внутри автономной цели; `plannerPicks` — id из ответа внутренней
    ///   модели (не более двух первых используются).
    /// - Output: выбор фрагментов для этого хода; nil — ход идёт без блока
    ///   архива (нет БД или ошибка выборки).
    /// - What: лениво запускает импорт и делегирует отбор селектору.
    /// - Dependencies: `PromptArchiveSelector.resolve`, `preloadIfNeeded`.
    package func selection(decision: HarnessDecision,
                   message: String,
                   isContinuation: Bool,
                   isGoalTurn: Bool,
                   plannerPicks: [String]) -> PromptArchiveSelector.Selection? {
        preloadIfNeeded()
        guard let connection = database.db else { return nil }
        do {
            return try PromptArchiveSelector.resolve(
                decision: decision, message: message,
                isContinuation: isContinuation, isGoalTurn: isGoalTurn,
                plannerPicks: plannerPicks, db: connection)
        } catch {
            AppLog.append("⚠️ Prompt archive selection failed: \(error)")
            return nil
        }
    }

    /// - Input: нет.
    /// - Output: словарь `ready/detail/fragments/commit/license/allowedFragments`.
    /// - What: снимок статуса для API/диагностики; счётчики читаются из БД,
    ///   отсутствие БД не считается ошибкой.
    /// - Dependencies: `importState`, `PromptArchiveStore`, `PromptArchiveReview`.
    package func status() -> [String: Any] {
        let (finished, error) = importState.withLock { ($0.finished, $0.error) }
        var result: [String: Any] = [
            "ready": finished,
            "detail": error ?? (finished ? "ready" : "not imported yet")
        ]
        // Before a finished import the tables may be absent; a failed import
        // is already reported through `detail`.
        if finished, error == nil, let connection = database.db {
            if let count = AppLog.attempt("Count prompt archive fragments", {
                try PromptArchiveStore.fragmentCount(connection)
            }) {
                result["fragments"] = count
            }
            if let meta = AppLog.attempt("Read prompt archive meta", {
                try PromptArchiveStore.meta(connection)
            }) ?? nil {
                result["commit"] = String(meta.commitSHA.prefix(12))
                result["license"] = meta.license
            }
        }
        result["allowedFragments"] = PromptArchiveReview.allowed.count
        return result
    }
}
