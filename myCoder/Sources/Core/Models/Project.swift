import Foundation

public struct Project: Identifiable, Codable {
    public let id: String
    public var name: String
    public var path: String
    public var description: String?
    public var agent: String?
    public var tasks: [TaskItem]?
    public var goal: Goal?
    public let createdAt: Date
    public var lastOpenedAt: Date
    
    public init(id: String = UUID().uuidString, name: String, path: String, description: String? = nil, agent: String? = nil) {
        self.id = id
        self.name = name
        self.path = path
        self.description = description
        self.agent = agent
        self.tasks = nil
        self.goal = nil
        // Один захват времени: `lastOpenedAt == createdAt` для нового
        // проекта — инвариант, на который опирается UI («Открыт только
        // что») и тесты. Два отдельных Date() давали разброс в тик
        // (flake ProjectModelTests 2026-11-21).
        let now = Date()
        self.createdAt = now
        self.lastOpenedAt = now
    }
    
    public var initials: String {
        let words = name.split(separator: " ")
        if words.count >= 2 {
            return "\(words[0].prefix(1))\(words[1].prefix(1))".uppercased()
        }
        return String(name.prefix(2)).uppercased()
    }
}
