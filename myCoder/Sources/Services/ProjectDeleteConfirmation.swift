import Foundation

/// Confirmation gate for destructive project deletion (plan Раздел 8 п.24/п.54).
/// GitHub-style "type the project name to delete" so a stray click can never
/// wipe a project's data. The plan also requires the confirm dialog to state
/// explicitly WHAT will be deleted (data dir only — user files are untouched).
enum ProjectDeleteConfirmation {

    /// Whether the typed text equals the project name. Trimmed on input only;
    /// comparison is case-sensitive, exactly like the GitHub repo-delete flow.
    static func isConfirmed(projectName: String, typed: String) -> Bool {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == projectName
    }

    /// Human-readable list of what will be physically deleted for the confirm
    /// dialog (plan п.24: "с указанием, что будет удалено физически").
    /// Директива 2026-11-14: БАЗА ОДНА — per-project `project.db` не
    /// называется отдельной базой: это служебный индекс/кэш внутри каталога
    /// данных проекта и удаляется вместе с ним; глобальная единая база
    /// приложения не затрагивается.
    static func deletionDescription(projectPath: String) -> String {
        let dataDir = ProjectDatabaseLocator.projectMimoDir(projectPath: projectPath)
        let snapshots = ProjectDatabaseLocator.snapshotsDir(projectPath: projectPath)
        return """
        • \(dataDir.path)/  (служебные данные проекта: индекс и кэши)
        • \(snapshots.path)/

        Ваши файлы проекта на диске НЕ удаляются. Единая глобальная база
        приложения (~/.mycoder/mycoder.db) не затрагивается.
        """
    }
}
