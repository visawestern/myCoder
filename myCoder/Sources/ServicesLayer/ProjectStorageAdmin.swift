import Foundation

import MyCoderCore
import MyCoderStorage
/// Pure per-project storage administration (plan Раздел 8 п.25/п.28):
/// real per-project DB sizes and bulk archive operations, testable without
/// touching the global database.
package enum ProjectStorageAdmin {

    /// Estimated size in bytes of the project's data inside the single global
    /// database (0 when the project has no data / DB missing). Директива
    /// 2026-11-14: БАЗА ОДНА — per-project `project.db` файла больше нет,
    /// размер считается по namespace проекта.
    /// - Input: `projectPath` — String
    /// - Output: Int64
    /// - What: Estimated size in bytes of the project's data inside the single global database (0 when the project has no data / DB missing). Директива 2026-11-14: БАЗА ОДНА — per-project `project.db` файла больше нет, размер считается по namespace проекта.
    /// - Dependencies: `FileManager.default`, `ProjectDatabaseManager.hasExistingDatabase`, `ProjectDatabaseManager.manager`, `ProjectNamespaceTransfer.estimatedSizeBytes`
    package static func projectDatabaseSize(projectPath: String) -> Int64 {
        // Директива владельца 2026-12-13: никакого <project>/.mycoder, в том
        // числе namespace.txt. Наличие данных определяется по namespace-
        // таблицам в основной базе (лёгкий readonly-запрос sqlite_master), а
        // размер — по строкам этих таблиц.
        guard FileManager.default.fileExists(atPath: projectPath),
              ProjectDatabaseManager.hasExistingDatabase(projectPath: projectPath),
              let manager = try? ProjectDatabaseManager.manager(forProjectPath: projectPath) else {
            return 0
        }
        return (try? ProjectNamespaceTransfer.estimatedSizeBytes(manager)) ?? 0
    }

    /// Archive every non-archived project not opened in the last N days
    /// (plan Раздел 8 п.25 — user-driven bulk archive, never automatic).
    /// - Input: `days` — Int, `now` — Date, `projects` — [ProjectRegistryEntry]
    /// - Output: [ProjectRegistryEntry]
    /// - What: Archive every non-archived project not opened in the last N days (plan Раздел 8 п.25 — user-driven bulk archive, never automatic).
    /// - Dependencies: `ProjectRegistryEntry`
    package static func archiveAllInactive(days: Int, now: Date = Date(), in projects: [ProjectRegistryEntry]) -> [ProjectRegistryEntry] {
        let cutoff = now.addingTimeInterval(-Double(days) * 86400)
        return projects.map { entry in
            guard !entry.isArchived, entry.lastOpenedAt < cutoff else { return entry }
            var updated = entry
            updated.archivedAt = now
            return updated
        }
    }

    // MARK: - Quota (plan Раздел 8 п.50)

    /// A read-only snapshot of total per-project storage vs. a threshold.
    /// Informative, not blocking: the UI offers archiving as a remedy.
    package struct StorageQuotaStatus: Equatable {
        package let totalBytes: Int64
        package let thresholdBytes: Int64

        package init(totalBytes: Int64, thresholdBytes: Int64, archivableBytes: Int64, archivedBytes: Int64) {
            self.totalBytes = totalBytes
            self.thresholdBytes = thresholdBytes
            self.archivableBytes = archivableBytes
            self.archivedBytes = archivedBytes
        }
        /// Bytes used by ACTIVE projects that are archivable (not opened in
        /// `inactiveDays`) — the actionable "free up by archiving" number.
        package let archivableBytes: Int64
        /// Bytes used by already-archived projects (not reclaimable by archiving
        /// again, but relevant context for the storage panel).
        package let archivedBytes: Int64

        package var isOverQuota: Bool { totalBytes > thresholdBytes }
        package var overByBytes: Int64 { max(0, totalBytes - thresholdBytes) }
        package var overPercent: Int { thresholdBytes > 0 ? Int((Double(totalBytes) / Double(thresholdBytes) * 100).rounded()) : 0 }
    }

    /// Aggregate every per-project DB size (real on-disk bytes) and compare
    /// against the threshold. `inactiveDays` defines which active projects
    /// count as "archivable" for the suggested cleanup.
    /// - Input: `projects` — [ProjectRegistryEntry], `thresholdBytes` — Int64, `inactiveDays` — Int, `now` — Date
    /// - Output: StorageQuotaStatus
    /// - What: Aggregate every per-project DB size (real on-disk bytes) and compare against the threshold. `inactiveDays` defines which active projects count as "archivable" for the suggested cleanup.
    /// - Dependencies: `ProjectRegistryEntry`, `StorageQuotaStatus`
    package static func quotaStatus(projects: [ProjectRegistryEntry],
                            thresholdBytes: Int64,
                            inactiveDays: Int = 30,
                            now: Date = Date()) -> StorageQuotaStatus {
        let cutoff = now.addingTimeInterval(-Double(inactiveDays) * 86400)
        var total: Int64 = 0
        var archivable: Int64 = 0
        var archived: Int64 = 0
        for entry in projects {
            let size = projectDatabaseSize(projectPath: entry.path)
            total += size
            if entry.isArchived {
                archived += size
            } else if entry.lastOpenedAt < cutoff {
                archivable += size
            }
        }
        return StorageQuotaStatus(totalBytes: total,
                                  thresholdBytes: thresholdBytes,
                                  archivableBytes: archivable,
                                  archivedBytes: archived)
    }
}
