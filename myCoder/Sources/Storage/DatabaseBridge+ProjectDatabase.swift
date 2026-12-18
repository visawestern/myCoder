import Foundation
import MyCoderCore

/// Разрешение per-project БД из моста (вынесено из `DatabaseBridge.swift`
/// при достижении лимита 600 строк, стандарт проекта).
extension DatabaseBridge {

    /// Находит БД проекта по пути.
    ///
    /// - Input: `candidatePath` — путь к каталогу проекта.
    /// - Output: `ProjectDatabaseManager?` — менеджер БД проекта или nil
    ///   (пустой путь, нет каталога, ошибка открытия).
    /// - What: открывает per-project БД относительно `projectHomeDirectory`
    ///   (в тестах — изолированный home) или домашнего каталога пользователя.
    ///
    /// Чаты здесь больше не хранятся (указание владельца 2026-10-29: все
    /// чаты — в базе программы, не в папке проекта). Файл проекта нужен
    /// только для метаданных, не являющихся чатом, — черновиков мастера
    /// спецификации.
    /// - Dependencies: `ProjectDatabaseManager`, `projectHomeDirectory`,
    ///   `FileManager`.
    package func resolveProjectDatabase(for candidatePath: String) -> ProjectDatabaseManager? {
        guard !candidatePath.isEmpty else { return nil }
        return AppLog.attempt("Open project database for \(candidatePath)") {
            try ProjectDatabaseManager.manager(
                forProjectPath: candidatePath,
                homeDirectory: projectHomeDirectory ?? FileManager.default.homeDirectoryForCurrentUser
            )
        }
    }
}
