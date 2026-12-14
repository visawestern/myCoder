import Foundation

package struct GitChanges {
    package let additions: Int
    package let deletions: Int

    package init(additions: Int, deletions: Int) {
        self.additions = additions
        self.deletions = deletions
    }
    
    package var net: Int { additions - deletions }
    package var formatted: String { "+\(additions) -\(deletions)" }
}

package struct FileChange: Identifiable {
    package let id = UUID()
    package let path: String
    package let additions: Int
    package let deletions: Int
    package let status: FileChangeStatus

    package init(path: String, additions: Int, deletions: Int, status: FileChangeStatus) {
        self.path = path
        self.additions = additions
        self.deletions = deletions
        self.status = status
    }
    
    package var displayStatus: String {
        switch status {
        case .edited: return "Edited"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .renamed: return "Renamed"
        }
    }
}

package enum FileChangeStatus: String {
    case edited, added, deleted, renamed
}

package struct TaskStep: Identifiable {
    package let id: UUID
    package let title: String
    package var status: StepStatus

    package init(id: UUID = UUID(), title: String, status: StepStatus) {
        self.id = id
        self.title = title
        self.status = status
    }
}

package enum StepStatus: String {
    case completed, inProgress, waiting
}

package struct TaskProgress {
    package let steps: [TaskStep]

    package init(steps: [TaskStep]) {
        self.steps = steps
    }
    
    package var completedCount: Int { steps.filter { $0.status == .completed }.count }
    package var waitingCount: Int { steps.filter { $0.status == .waiting }.count }
    package var inProgressCount: Int { steps.filter { $0.status == .inProgress }.count }
    package var totalCount: Int { steps.count }
    package var formatted: String { "\(completedCount)/\(totalCount)" }
}

package enum ProviderStatus: String, Codable {
    case enabled, disabled
}
