import Foundation

package struct Workspace: Identifiable, Codable, Equatable {
    package let id: String
    package var name: String
    package var path: String
    package var branch: String?
    package var tasks: [WorkspaceTask]
    
    package init(id: String = UUID().uuidString, name: String, path: String, branch: String? = nil, tasks: [WorkspaceTask] = []) {
        self.id = id
        self.name = name
        self.path = path
        self.branch = branch
        self.tasks = tasks
    }
}

package struct WorkspaceTask: Identifiable, Codable, Equatable {
    package let id: String
    package var title: String
    package var status: TaskStatus
    package var duration: String?
    
    package init(id: String = UUID().uuidString, title: String, status: TaskStatus = .pending, duration: String? = nil) {
        self.id = id
        self.title = title
        self.status = status
        self.duration = duration
    }
}
