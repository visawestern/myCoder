import Foundation
import MyCoderCore

/// Pure logic for the explicit storage-reset scenarios (plan Раздел 8 Блок 1 п.10).
/// Only the explicit full-database scope removes persistent data. Cache-only
/// clearing is handled by the UI's reconstructible rendering caches.
package enum StorageResetScope: Equatable {
    /// Clear discardable chat rendering caches, not the database.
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

/// Fixed order shared by the existing initial and retry removal passes.
package enum StorageResetDatabaseMember: String, CaseIterable, Sendable {
    case database = ""
    case rollbackJournal = "-journal"
    case wal = "-wal"
    case sharedMemory = "-shm"
}

/// Evidence from actual lower-pass attempts only. A skipped existence check
/// produces neither outcome, and no file paths or errors are retained here.
package struct StorageResetRetryObservation: Sendable {
    private var resolved: Set<StorageResetDatabaseMember> = []
    private var failed: Set<StorageResetDatabaseMember> = []

    package init() {}

    /// - Input: the member removed by the existing retry pass.
    /// - Output: none.
    /// - What: marks only that member conclusively resolved.
    /// - Dependencies: Set.
    package mutating func recordRemoved(_ member: StorageResetDatabaseMember) {
        failed.remove(member)
        resolved.insert(member)
    }

    /// - Input: the member involved and its existing removal error.
    /// - Output: none.
    /// - What: treats exact not-found as resolved without retaining the error.
    /// - Dependencies: StorageResetLogic.isMissingRemoval.
    package mutating func recordFailure(_ member: StorageResetDatabaseMember, error: Error) {
        if StorageResetLogic.isMissingRemoval(error) {
            recordRemoved(member)
        } else {
            resolved.remove(member)
            failed.insert(member)
        }
    }

    /// - Input: failures from the first pass and whether the retry targeted that database.
    /// - Output: true if any primary removal failure remains.
    /// - What: only a matching, confirmed retry clears an earlier failure.
    /// - Dependencies: Set.
    fileprivate func hasUnresolvedFailure(
        initial: Set<StorageResetDatabaseMember>, sameDatabase: Bool
    ) -> Bool {
        !failed.isEmpty || !(sameDatabase ? initial.subtracting(resolved) : initial).isEmpty
    }
}

/// Only failures explicitly observed by this reset scope. An empty value
/// does not establish that the lower-level cache wipe removed every file.
package struct StorageResetObservation: Equatable, Sendable {
    package fileprivate(set) var legacyRemovalFailed = false
    package fileprivate(set) var databaseRemovalFailed = false
    package fileprivate(set) var reopenFailed = false

    package init() {}

    package fileprivate(set) var cacheClearFailed = false

    package var isIncomplete: Bool {
        legacyRemovalFailed || databaseRemovalFailed || reopenFailed || cacheClearFailed
    }

    /// - Input: whether clearing the rendering caches failed.
    /// - Output: updated observation preserving any previous full-reset warning.
    /// - What: the cache action cannot resolve a failure from a different action.
    /// - Dependencies: StorageResetObservation.
    package func recordingCacheClearFailure(_ failed: Bool) -> StorageResetObservation {
        var result = self
        result.cacheClearFailed = failed
        return result
    }

    /// - Input: latest observation and the reset scope that produced it.
    /// - Output: persistent observation for the Storage panel.
    /// - What: a cache-only reset does not reevaluate an earlier legacy failure.
    /// - Dependencies: StorageResetScope.
    package func applying(_ latest: StorageResetObservation, for scope: StorageResetScope) -> StorageResetObservation {
        var merged = latest
        if scope == .appCacheOnly { merged.legacyRemovalFailed = legacyRemovalFailed }
        return merged
    }
}

package enum StorageResetLogic {
    /// - Input: existing plan, canonical database path, removal and reopen actions.
    /// - Output: observed failures without paths or underlying errors.
    /// - What: handles a reopen whose callback does not report retry evidence.
    /// - Dependencies: executeObservingFailures(_:databasePath:retryDatabasePath:remove:reopen:).
    package static func executeObservingFailures(
        _ plan: StorageResetPlan,
        databasePath: String,
        remove: (String) throws -> Void,
        reopen: () throws -> Void
    ) -> StorageResetObservation {
        executeObservingFailures(plan, databasePath: databasePath, retryDatabasePath: nil, remove: remove) { _ in
            try reopen()
        }
    }

    /// - Input: existing plan, planned and retry database paths, removal and reopen actions.
    /// - Output: observed failures without paths or underlying errors.
    /// - What: executes the original action order and pairs only matching retry evidence.
    /// - Dependencies: StorageResetRetryObservation, isMissingRemoval.
    package static func executeObservingFailures(
        _ plan: StorageResetPlan,
        databasePath: String,
        retryDatabasePath: String?,
        remove: (String) throws -> Void,
        reopen: (inout StorageResetRetryObservation) throws -> Void
    ) -> StorageResetObservation {
        var observation = StorageResetObservation()
        guard plan.scope == .fullDatabase else { return observation }
        var initialFailures: Set<StorageResetDatabaseMember> = []
        for path in plan.deletesPaths {
            for member in StorageResetDatabaseMember.allCases {
                do {
                    try remove(path + member.rawValue)
                } catch {
                    guard !isMissingRemoval(error) else { continue }
                    if path == databasePath {
                        initialFailures.insert(member)
                    } else {
                        observation.legacyRemovalFailed = true
                    }
                }
            }
        }
        var retries = StorageResetRetryObservation()
        do {
            try reopen(&retries)
        } catch {
            observation.reopenFailed = true
        }
        observation.databaseRemovalFailed = retries.hasUnresolvedFailure(
            initial: initialFailures, sameDatabase: retryDatabasePath == databasePath
        )
        return observation
    }

    /// - Input: a removal error that may mean the item was already absent.
    /// - Output: true only for known missing-file codes in their own domains.
    /// - What: prevents missing optional files from becoming reset warnings.
    /// - Dependencies: NSError, POSIXErrorCode.
    fileprivate static func isMissingRemoval(_ error: Error) -> Bool {
        let value = error as NSError
        if value.domain == NSCocoaErrorDomain {
            return value.code == NSFileNoSuchFileError || value.code == NSFileReadNoSuchFileError
        }
        return value.domain == NSPOSIXErrorDomain && value.code == Int(POSIXErrorCode.ENOENT.rawValue)
    }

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
            return StorageResetPlan(scope: scope, deletesPaths: [])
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
