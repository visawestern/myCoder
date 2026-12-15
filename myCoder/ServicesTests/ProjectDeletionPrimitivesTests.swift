import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые примитивы удаления проекта (отмена/прогресс) и guard-ветви
/// `ProjectDeletionExecutor.execute` без реальной БД.
@Suite("Project deletion — примитивы и guard")
struct ProjectDeletionPrimitivesTests {

    @Test("ProjectDeletionCancellation: cancel идемпотентен")
    func cancellation() {
        let c = ProjectDeletionCancellation()
        #expect(!c.isCancelled)
        c.cancel()
        #expect(c.isCancelled)
        c.cancel()
        #expect(c.isCancelled)
    }

    @Test("ProjectDeletionProgress: update/finish/snapshot")
    func progress() {
        let p = ProjectDeletionProgress()
        var s = p.snapshot
        #expect(s.completed == 0 && s.total == 0 && !s.finished)

        p.update(completed: 3, total: 10)
        s = p.snapshot
        #expect(s.completed == 3 && s.total == 10 && !s.finished)

        p.finish()
        s = p.snapshot
        #expect(s.finished)
        #expect(s.completed == 3 && s.total == 10)
    }

    @Test("execute: пустой/небезопасный путь → failed без удаления")
    func executeUnsafePath() {
        let outcome = ProjectDeletionExecutor.execute(projectPath: "  ")
        guard case .failed(let message) = outcome else {
            Issue.record("expected .failed")
            return
        }
        #expect(message.contains("unsafe"))
    }

    @Test("deleteProjectData: невалидный путь → false")
    func deleteInvalidPath() {
        #expect(!ProjectDeletionExecutor.deleteProjectData(projectPath: ""))
    }
}
