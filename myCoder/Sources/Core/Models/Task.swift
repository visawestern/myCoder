import Foundation

package enum TaskStatus: String, Codable {
    case pending
    case inProgress
    case done
    case failed
}

package struct TaskItem: Identifiable, Codable {
    package let id: String
    package var title: String
    package var description: String?
    package var status: TaskStatus
    package var assignee: String?
    package var duration: String?
    package var createdAt: Date?
    
    package init(id: String = UUID().uuidString, title: String, description: String? = nil, status: TaskStatus = .pending, duration: String? = nil) {
        self.id = id
        self.title = title
        self.description = description
        self.status = status
        self.duration = duration
        self.createdAt = Date()
    }
}

package struct Goal: Identifiable, Codable {
    package let id: String
    package var title: String
    package var description: String?
    package var status: TaskStatus
    package var tasks: [TaskItem]
    package var isComplete: Bool
    package let createdAt: Date?
    
    package init(id: String = UUID().uuidString, title: String, description: String? = nil, tasks: [TaskItem] = [], isComplete: Bool = false) {
        self.id = id
        self.title = title
        self.description = description
        self.status = isComplete ? .done : .pending
        self.tasks = tasks
        self.isComplete = isComplete
        self.createdAt = Date()
    }
    
    package var completedTasks: Int {
        tasks.filter { $0.status == .done }.count
    }
    
    package var progress: Double {
        guard !tasks.isEmpty else { return 0 }
        return Double(completedTasks) / Double(tasks.count)
    }
    
    package var progressText: String {
        "\(completedTasks)/\(tasks.count)"
    }
    
    package var statsText: String {
        "\(progressText) · 2m · 89K tokens"
    }
}
