import Foundation

public struct GitChanges {
    public let additions: Int
    public let deletions: Int

    public init(additions: Int, deletions: Int) {
        self.additions = additions
        self.deletions = deletions
    }
    
    public var net: Int { additions - deletions }
    public var formatted: String { "+\(additions) -\(deletions)" }
}

public struct FileChange: Identifiable {
    public let id = UUID()
    public let path: String
    public let additions: Int
    public let deletions: Int
    public let status: FileChangeStatus

    public init(path: String, additions: Int, deletions: Int, status: FileChangeStatus) {
        self.path = path
        self.additions = additions
        self.deletions = deletions
        self.status = status
    }
    
    public var displayStatus: String {
        switch status {
        case .edited: return "Edited"
        case .added: return "Added"
        case .deleted: return "Deleted"
        case .renamed: return "Renamed"
        }
    }
}

public enum FileChangeStatus: String {
    case edited, added, deleted, renamed
}

public struct TaskStep: Identifiable {
    public let id: UUID
    public let title: String
    public var status: StepStatus

    public init(id: UUID = UUID(), title: String, status: StepStatus) {
        self.id = id
        self.title = title
        self.status = status
    }
}

public enum StepStatus: String {
    case completed, inProgress, waiting
}

public struct TaskProgress {
    public let steps: [TaskStep]

    public init(steps: [TaskStep]) {
        self.steps = steps
    }
    
    public var completedCount: Int { steps.filter { $0.status == .completed }.count }
    public var waitingCount: Int { steps.filter { $0.status == .waiting }.count }
    public var inProgressCount: Int { steps.filter { $0.status == .inProgress }.count }
    public var totalCount: Int { steps.count }
    public var formatted: String { "\(completedCount)/\(totalCount)" }
}

public enum ProviderStatus: String, Codable {
    case enabled, disabled
}
