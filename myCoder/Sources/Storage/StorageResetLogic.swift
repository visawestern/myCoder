import Foundation
import MyCoderCore

/// Pure logic for the explicit storage-reset scenarios (plan Раздел 8 Блок 1 п.10).
/// The app is HTTP-only (no local CLI): the cache-only scope clears the global
/// app database, while the full scope also removes the (legacy) project
/// registry file and every known per-project database. Decoupled from the UI so
/// it is unit-testable without touching real databases.
package enum StorageResetScope: Equatable {
    /// Clear the app database (`~/.mycoder/mycoder.db`).
    case appCacheOnly
    /// Wipe the app database, the project registry and the fallback project
    /// data folder. Per-project `<project>/.mycoder/project.db` files are NOT
    /// part of the scenario — for all projects there is ONE database
    /// (`~/.mycoder/mycoder.db`), user directive 2026-11-14.
    case fullDatabase
}

package struct StorageResetPlan: Equatable {
    package let scope: StorageResetScope
    /// Paths that will be deleted by this scenario.
    package let deletesPaths: [String]

    package init(scope: StorageResetScope, deletesPaths: [String]) {
        self.scope = scope
        self.deletesPaths = deletesPaths
    }
}

package enum StorageResetLogic {
    /// Build the concrete plan for a given scope. Paths are relative to the
    /// provided home directory.
    /// - Input: `scope` — StorageResetScope, `homeDirectory` — URL, `projectPaths` — [String]
    /// - Output: StorageResetPlan
    /// - What: Build the concrete plan for a given scope. Paths are relative to the provided home directory.
    /// - Dependencies: `StorageResetScope`, `StorageResetPlan`, `MyCoderPaths.globalDatabaseURL`, `MyCoderPaths.registryURL`, `MyCoderPaths.appDir`
    package static func plan(for scope: StorageResetScope,
                     homeDirectory: URL,
                     projectPaths: [String] = []) -> StorageResetPlan {
        let dbURL = MyCoderPaths.globalDatabaseURL(homeDirectory: homeDirectory)
        switch scope {
        case .appCacheOnly:
            return StorageResetPlan(scope: scope, deletesPaths: [dbURL.path])
        case .fullDatabase:
            var paths = [
                dbURL.path,
                // Legacy side registry. Projects now live in the database, so
                // this file is only cleaned up if an older build left it behind.
                MyCoderPaths.registryURL(homeDirectory: homeDirectory).path
            ]
            // Директива 2026-11-14: БАЗА ОДНА для всех проектов
            // (`~/.mycoder/mycoder.db`). Per-project файлы
            // (`<project>/.mycoder/project.db`) не являются самостоятельными
            // базами и не включаются в сценарий очистки: перечисление их в
            // предупреждении «Будут удалены» пугало и противоречило модели
            // единой базы.
            paths.append(
                MyCoderPaths.appDir(homeDirectory: homeDirectory)
                    .appendingPathComponent("projects", isDirectory: true).path
            )
            var seen = Set<String>()
            let unique = paths.filter { seen.insert($0).inserted }
            return StorageResetPlan(scope: scope, deletesPaths: unique)
        }
    }

    /// Human-readable list of paths a plan will delete. The caller supplies
    /// the localized heading so this stays free of hardcoded UI strings.
    /// - Input: `plan` — StorageResetPlan
    /// - Output: String
    /// - What: Human-readable list of paths a plan will delete. The caller supplies the localized heading so this stays free of hardcoded UI strings.
    /// - Dependencies: `StorageResetPlan`
    package static func summary(for plan: StorageResetPlan) -> String {
        plan.deletesPaths.map { "  - \($0)" }.joined(separator: "\n")
    }
}

/// Normalizes project/session identifiers to fix the "pile of UUIDs" root cause
/// (plan Раздел 8 Блок 1 п.4 / Блок 2 п.17). A project id is the canonicalized
/// absolute path; a session id is a stable UUID minted once.
package enum IdentifierNormalization {
    /// Canonicalize a project path to a stable id (resolve symlinks, strip trailing slash).
    /// - Input: `path` — String
    /// - Output: String
    /// - What: Canonicalize a project path to a stable id (resolve symlinks, strip trailing slash).
    /// - Dependencies: нет
    package static func projectID(for path: String) -> String {
        let url = URL(fileURLWithPath: path)
        let standardized = url.standardizedFileURL.path
        return standardized.hasSuffix("/") ? String(standardized.dropLast()) : standardized
    }

    /// True if two raw paths refer to the same canonical project.
    /// - Input: `a` — String, `b` — String
    /// - Output: Bool
    /// - What: True if two raw paths refer to the same canonical project.
    /// - Dependencies: нет
    package static func sameProject(_ a: String, _ b: String) -> Bool {
        projectID(for: a) == projectID(for: b)
    }
}
