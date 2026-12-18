import Foundation
import CryptoKit
import MyCoderCore

/// Пространство имён таблиц проекта в единой глобальной БД
/// (`~/.mycoder/mycoder.db`). Директива 2026-11-14: «БАЗА ОДНА» — вместо
/// отдельного файла `<project>/.mycoder/project.db` все данные каждого
/// проекта живут в единой базе под таблицами с общим префиксом.
package enum ProjectTableNamespace {
    /// Префикс таблиц проекта: `p_<hex16>` от канонического пути проекта.
    /// SHA-256 гарантирует детерминированность и практическое отсутствие
    /// коллизий; имя безопасно для SQL (только hex — не зависит от Unicode
    /// и специальных символов в пути).
    ///
    /// Вход: projectID (канонический путь, `IdentifierNormalization.projectID`).
    /// Выход: префикс `p_xxxxxxxxxxxxxxxx`.
    /// Зависимости: CryptoKit.
    /// - Input: `projectID` — String
    /// - Output: String
    /// - What: Префикс таблиц проекта: `p_<hex16>` от канонического пути проекта. SHA-256 гарантирует детерминированность и практическое отсутствие коллизий; имя безопасно для SQL (только hex — не зависит от Unicode и специальных символов в пути).
    /// - Dependencies: `SHA256.hash`
    package static func tablePrefix(projectID: String) -> String {
        let digest = SHA256.hash(data: Data(projectID.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "p_" + String(hex.prefix(16))
    }

    /// Полное имя таблицы проекта в единой БД: `p_<hex16>_<base>`.
    ///
    /// Вход: projectID (канонический путь), базовое имя таблицы
    /// (например "sessions", "messages").
    /// Выход: имя таблицы.
    /// Зависимости: `tablePrefix`.
    /// - Input: `projectID` — String, `base` — String
    /// - Output: String
    /// - What: Полное имя таблицы проекта в единой БД: `p_<hex16>_<base>`.
    /// - Dependencies: нет
    package static func tableName(projectID: String, base: String) -> String {
        "\(tablePrefix(projectID: projectID))_\(base)"
    }
}
