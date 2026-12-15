import Foundation

import MyCoderCore
import MyCoderStorage
package enum ProjectDeletionBackupPolicy {
    package static func canProceed(
        databaseExists: Bool,
        backupCreated: Bool,
        backupPreserved: Bool
    ) -> Bool {
        !databaseExists || (backupCreated && backupPreserved)
    }
}

package enum ProjectDeletionOutcomeLogic {
    package enum Outcome: Equatable, Sendable {
        case completed
        case cancelled(completed: Int, total: Int)
        case failed(String)
    }

    package enum NoticeOutcome: Equatable {
        case cancelled
        case failed
    }

    package struct Notice: Equatable {
        package let outcome: NoticeOutcome
        package let title: String
        package let message: String

        package init(outcome: NoticeOutcome, title: String, message: String) {
            self.outcome = outcome
            self.title = title
            self.message = message
        }
    }

    package static func shouldRemoveRegistryEntry(_ outcome: Outcome) -> Bool {
        if case .completed = outcome { return true }
        return false
    }

    package static func notice(_ outcome: Outcome) -> Notice? {
        switch outcome {
        case .completed:
            return nil
        case let .cancelled(completed, total):
            return Notice(
                outcome: .cancelled,
                title: "Project deletion cancelled",
                message: "The project data was not fully deleted (\(completed) of \(total) items processed). The registry entry was kept."
            )
        case let .failed(reason):
            return Notice(
                outcome: .failed,
                title: "Project deletion failed",
                message: "myCoder kept the registry entry because project data could not be deleted: \(reason)"
            )
        }
    }
}
