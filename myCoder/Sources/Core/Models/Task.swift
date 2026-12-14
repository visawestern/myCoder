import Foundation

public enum TaskStatus: String, Codable {
    case pending
    case inProgress
    case done
    case failed
}

public struct TaskItem: Identifiable, Codable {
    public let id: String
    public var title: String
    public var description: String?
    public var status: TaskStatus
    public var assignee: String?
    public var duration: String?
    public var createdAt: Date?
    
    public init(id: String = UUID().uuidString, title: String, description: String? = nil, status: TaskStatus = .pending, duration: String? = nil) {
        self.id = id
        self.title = title
        self.description = description
        self.status = status
        self.duration = duration
        self.createdAt = Date()
    }
}

public struct Goal: Identifiable, Codable {
    public let id: String
    public var title: String
    public var description: String?
    public var status: TaskStatus
    public var tasks: [TaskItem]
    public var isComplete: Bool
    public let createdAt: Date?
    
    public init(id: String = UUID().uuidString, title: String, description: String? = nil, tasks: [TaskItem] = [], isComplete: Bool = false) {
        self.id = id
        self.title = title
        self.description = description
        self.status = isComplete ? .done : .pending
        self.tasks = tasks
        self.isComplete = isComplete
        self.createdAt = Date()
    }
    
    public var completedTasks: Int {
        tasks.filter { $0.status == .done }.count
    }
    
    public var progress: Double {
        guard !tasks.isEmpty else { return 0 }
        return Double(completedTasks) / Double(tasks.count)
    }
    
    public var progressText: String {
        "\(completedTasks)/\(tasks.count)"
    }
    
    public var statsText: String {
        "\(progressText) · 2m · 89K tokens"
    }
}
