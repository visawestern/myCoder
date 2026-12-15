import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `Models/Project.swift`: init (дефолтный id, опциональные поля),
/// вычисляемые `initials` (два слова → две буквы, одно слово → префикс,
/// пустое имя), Codable-roundtrip с вложенными tasks/goal.
@Suite("Project — модель проекта")
struct ProjectModelTests {

    @Test("init: дефолтный id + все поля")
    func initDefaults() {
        let project = Project(name: "My Coder", path: "/tmp/p")
        #expect(!project.id.isEmpty)
        #expect(project.name == "My Coder")
        #expect(project.path == "/tmp/p")
        #expect(project.description == nil)
        #expect(project.agent == nil)
        #expect(project.tasks == nil)
        #expect(project.goal == nil)
        #expect(project.createdAt <= Date())
        #expect(project.lastOpenedAt == project.createdAt)

        let full = Project(id: "p1", name: "Full", path: "/x",
                           description: "описание", agent: "build")
        #expect(full.id == "p1")
        #expect(full.description == "описание")
        #expect(full.agent == "build")
    }

    @Test("initials: два слова, одно слово, пустое, лишние пробелы")
    func initials() {
        #expect(Project(name: "My Coder", path: "/x").initials == "MC")
        #expect(Project(name: "opencode", path: "/x").initials == "OP")
        #expect(Project(name: "a b c", path: "/x").initials == "AB")
        #expect(Project(name: "", path: "/x").initials == "")
        #expect(Project(name: "one", path: "/x").initials == "ON")
    }

    @Test("Codable: roundtrip сохраняет задачи и цель")
    func codableRoundTrip() throws {
        let project = Project(id: "p1", name: "С проектом", path: "/x", agent: "plan")
        var mutable = project
        mutable.tasks = [TaskItem(id: "t1", title: "шаг", status: .done)]
        mutable.goal = Goal(id: "g1", title: "цель", isComplete: true)

        let data = try JSONEncoder().encode(mutable)
        let decoded = try JSONDecoder().decode(Project.self, from: data)
        #expect(decoded.id == "p1")
        #expect(decoded.name == "С проектом")
        #expect(decoded.tasks?.count == 1)
        #expect(decoded.tasks?.first?.status == .done)
        #expect(decoded.goal?.title == "цель")
    }
}