import Foundation

import MyCoderCore
import MyCoderStorage
/// Confirmation gate for destructive project deletion (plan Раздел 8 п.24/п.54).
/// GitHub-style "type the project name to delete" so a stray click can never
/// wipe a project's data. The plan also requires the confirm dialog to state
/// explicitly WHAT will be deleted (data dir only — user files are untouched).
package enum ProjectDeleteConfirmation {

    /// Whether the typed text equals the project name. Trimmed on input only;
    /// comparison is case-sensitive, exactly like the GitHub repo-delete flow.
    /// - Input: `projectName` — String, `typed` — String
    /// - Output: Bool
    /// - What: Whether the typed text equals the project name. Trimmed on input only; comparison is case-sensitive, exactly like the GitHub repo-delete flow.
    /// - Dependencies: нет
    package static func isConfirmed(projectName: String, typed: String) -> Bool {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == projectName
    }

    /// Human-readable list of what will be physically deleted for the confirm
    /// dialog (plan п.24: "с указанием, что будет удалено физически").
    /// Директива владельца 2026-12-13: данные проекта живут только в его
    /// namespace основной базы; отдельной служебной папки в проекте нет.
    /// - Input: `_` — String
    /// - Output: String
    /// - What: Human-readable list of what will be physically deleted for the confirm dialog (plan п.24: "с указанием, что будет удалено физически"). Директива владельца 2026-12-13: данные проекта живут только в его namespace основной базы; отдельной служебной папки в проекте нет.
    /// - Dependencies: нет
    package static func deletionDescription(projectPath _: String) -> String {
        """
        • Таблицы этого проекта в основной базе приложения (~/.mycoder/mycoder.db): чаты, индекс файлов, граф кода, чеклист и снимки

        Ваши файлы проекта на диске НЕ удаляются.
        """
    }
}
