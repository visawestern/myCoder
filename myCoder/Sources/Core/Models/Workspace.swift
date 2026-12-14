import Foundation

public struct Workspace: Identifiable, Codable, Equatable {
    public let id: String
    public var name: String
    public var path: String
    public var branch: String?
    public var tasks: [WorkspaceTask]
    
    public init(id: String = UUID().uuidString, name: String, path: String, branch: String? = nil, tasks: [WorkspaceTask] = []) {
        self.id = id
        self.name = name
        self.path = path
        self.branch = branch
        self.tasks = tasks
    }
}

public struct WorkspaceTask: Identifiable, Codable, Equatable {
    public let id: String
    public var title: String
    public var status: TaskStatus
    public var duration: String?
    
    public init(id: String = UUID().uuidString, title: String, status: TaskStatus = .pending, duration: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.duration = duration
    }
}
