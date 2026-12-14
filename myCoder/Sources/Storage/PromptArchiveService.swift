import Foundation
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
package final class PromptArchiveService {
    package static let shared = PromptArchiveService()

    private let lock = NSLock()
    private var importFinished = false
    private var importError: String?

    /// Id схемы менеджера БД, в котором живут таблицы архива (v7).
    package static let schemaVersion = 7

    private init() {}

    /// - Input: нет.
    /// - Output: нет — заполняет `importFinished`/`importError` и пишет лог.
    /// - What: импорт при старте (из фона); идемпотентен, повторные вызовы —
    ///   no-op. Ошибка импорта запоминается, а не роняет приложение.
    /// - Dependencies: `PromptArchiveBundle`, `PromptArchiveStore`,
    ///   `DatabaseManager.shared`, `lock`.
    package func preloadIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !importFinished else { return }
        do {
            let snapshot = try PromptArchiveBundle.load()
            guard let connection = DatabaseManager.shared.db else {
                importError = "database is not available"
                return
            }
            let result = try PromptArchiveStore.importSnapshot(snapshot, into: connection)
            importFinished = true
            switch result {
            case .imported(let count):
                AppLog.append("📚 Prompt archive imported: \(count) fragments (commit \(snapshot.manifest.commit.prefix(12)))")
            case .upToDate:
                AppLog.append("📚 Prompt archive is up to date (\(snapshot.fragments.count) fragments)")
            }
        } catch {
            importError = String(describing: error)
            AppLog.append("⚠️ Prompt archive import failed: \(error)")
        }
    }

    /// Готов ли архив к выбору (для API и диагностики).
    package var isReady: Bool {
        lock.lock(); defer { lock.unlock() }
        return importFinished
    }

    package var statusDetail: String {
        lock.lock(); defer { lock.unlock() }
        if importFinished { return "ready" }
        return importError.map { "unavailable: \($0)" } ?? "not imported yet"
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
        guard let connection = DatabaseManager.shared.db else { return nil }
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
    /// - Dependencies: `lock`, `PromptArchiveStore`, `PromptArchiveReview`.
    package func status() -> [String: Any] {
        lock.lock()
        let finished = importFinished
        let error = importError
        lock.unlock()
        var result: [String: Any] = [
            "ready": finished,
            "detail": error ?? (finished ? "ready" : "not imported yet")
        ]
        if let connection = DatabaseManager.shared.db,
           let count = try? PromptArchiveStore.fragmentCount(connection) {
            result["fragments"] = count
        }
        if let connection = DatabaseManager.shared.db,
           let meta = try? PromptArchiveStore.meta(connection) {
            result["commit"] = String(meta.commitSHA.prefix(12))
            result["license"] = meta.license
        }
        result["allowedFragments"] = PromptArchiveReview.allowed.count
        return result
    }
}
