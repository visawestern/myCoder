import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectStorageStatsLogic {
    /// Identifier of the app-global database (standalone chats without a
    /// project). It is NOT a project: nothing was ever released publicly, so
    /// there is no "legacy project" to keep around (user directive).
    package static let globalIdentifier = "__global__"

    package struct Snapshot: Equatable {
        package let databaseSize: UInt64
        package let messageCount: Int
        package let active: Int
        package let archived: Int
        package let projectID: String

        package init(databaseSize: UInt64, messageCount: Int, active: Int, archived: Int, projectID: String) {
            self.databaseSize = databaseSize
            self.messageCount = messageCount
            self.active = active
            self.archived = archived
            self.projectID = projectID
        }
    }

    package struct SessionCount: Equatable {
        package let projectID: String
        package let active: Int
        package let archived: Int

        package init(projectID: String, active: Int, archived: Int) {
            self.projectID = projectID
            self.active = active
            self.archived = archived
        }
    }

    package struct Aggregate: Equatable {
        package let databaseSize: UInt64
        package let messageCount: Int
        package let snapshotSize: UInt64
        package let sessionCounts: [SessionCount]

        package init(databaseSize: UInt64, messageCount: Int, snapshotSize: UInt64, sessionCounts: [SessionCount]) {
            self.databaseSize = databaseSize
            self.messageCount = messageCount
            self.snapshotSize = snapshotSize
            self.sessionCounts = sessionCounts
        }
    }

    /// - Input: глобальный снимок, снимки проектов, размер снимка.
    /// - Output: суммарная статистика по уникальным проектам.
    /// - What: дедуплицирует проекты по id, сортирует и складывает размеры.
    /// - Dependencies: `Snapshot`, `Aggregate`.
    package static func aggregate(
        global: Snapshot,
        projects: [Snapshot],
        snapshotSize: UInt64
    ) -> Aggregate {
        var unique = [String: Snapshot]()
        for project in projects where project.projectID != global.projectID {
            unique[project.projectID] = project
        }
        let orderedProjects = unique.values.sorted { $0.projectID < $1.projectID }
        let all = [global] + orderedProjects
        return Aggregate(
            databaseSize: all.reduce(0) { $0 + $1.databaseSize },
            messageCount: all.reduce(0) { $0 + $1.messageCount },
            snapshotSize: snapshotSize,
            // Only real projects are listed per project. The global database
            // counts into the totals but never appears as a "Legacy" folder.
            sessionCounts: orderedProjects.map {
                SessionCount(projectID: $0.projectID, active: $0.active, archived: $0.archived)
            }
        )
    }
}
