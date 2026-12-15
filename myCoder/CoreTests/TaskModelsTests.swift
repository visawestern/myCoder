import Foundation
import Testing
@testable import MyCoderCore

/// Покрытие `Models/Task.swift`: `TaskStatus` (все кейсы + Codable roundtrip),
/// `TaskItem` (init со всеми дефолтами, поля), `Goal` (init, status выводится
/// из isComplete, вычисляемые completedTasks/progress/progressText/statsText).
@Suite("Task — модели задач и целей")
struct TaskModelsTests {

    @Test("TaskStatus: кейсы + rawValue + Codable roundtrip")
    func taskStatus() throws {
        #expect(TaskStatus.pending.rawValue == "pending")
        #expect(TaskStatus.inProgress.rawValue == "inProgress")
        #expect(TaskStatus.done.rawValue == "done")
        #expect(TaskStatus.failed.rawValue == "failed")
        let decoded = try JSONDecoder().decode(TaskStatus.self, from: Data(#""inProgress""#.utf8))
        #expect(decoded == .inProgress)
        let encoded = try JSONEncoder().encode(TaskStatus.failed)
        #expect(String(decoding: encoded, as: UTF8.self) == #""failed""#)
    }

    @Test("TaskItem: дефолты (id, status, createdAt) + все поля")
    func taskItem() {
        let bare = TaskItem(title: "Настроить CI")
        #expect(!bare.id.isEmpty)
        #expect(bare.title == "Настроить CI")
        #expect(bare.status == .pending)
        #expect(bare.description == nil)
        #expect(bare.assignee == nil)
        #expect(bare.duration == nil)
        #expect(bare.createdAt != nil)

        let full = TaskItem(id: "t1", title: "Фикс", description: "подробности",
                            status: .done, duration: "5m")
        #expect(full.id == "t1")
        #expect(full.status == .done)
        #expect(full.duration == "5m")
        #expect(full.description == "подробности")
    }

    @Test("Goal: init — status выводится из isComplete")
    func goalInit() {
        let pending = Goal(title: "Релиз")
        #expect(pending.status == .pending)
        #expect(pending.isComplete == false)
        #expect(pending.tasks.isEmpty)
        #expect(!pending.id.isEmpty)

        let complete = Goal(title: "Релиз 2", tasks: [], isComplete: true)
        #expect(complete.status == .done)
        #expect(complete.isComplete)
    }

    @Test("Goal: completedTasks/progress/progressText/statsText")
    func goalProgress() {
        let tasks = [
            TaskItem(title: "a", status: .done),
            TaskItem(title: "b", status: .inProgress),
            TaskItem(title: "c", status: .done),
            TaskItem(title: "d", status: .failed)
        ]
        let goal = Goal(title: "Спринт", tasks: tasks)
        #expect(goal.completedTasks == 2)
        #expect(abs(goal.progress - 0.5) < 0.0001)
        #expect(goal.progressText == "2/4")
        // statsText содержит счётчик (хвост — демо-цифры из UI-строки).
        #expect(goal.statsText.hasPrefix("2/4"))

        // Пустой список: прогресс 0, делитель не трогаем.
        let empty = Goal(title: "Пусто")
        #expect(empty.progress == 0)
        #expect(empty.progressText == "0/0")
    }

    @Test("Goal/TaskItem: Codable roundtrip сохраняет формы")
    func codableRoundTrip() throws {
        let goal = Goal(id: "g1", title: "Цель", description: "описание",
                        tasks: [TaskItem(id: "t1", title: "шаг", status: .done)])
        let data = try JSONEncoder().encode(goal)
        let decoded = try JSONDecoder().decode(Goal.self, from: data)
        #expect(decoded.id == "g1")
        #expect(decoded.title == "Цель")
        #expect(decoded.tasks.count == 1)
        #expect(decoded.tasks.first?.status == .done)
    }
}