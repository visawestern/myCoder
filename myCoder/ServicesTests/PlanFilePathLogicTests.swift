import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Plan file paths")
struct PlanFilePathLogicTests {

    @Test("plan documents are plan files")
    func planFiles() {
        #expect(PlanFilePathLogic.isPlanFile("plan.md"))
        #expect(PlanFilePathLogic.isPlanFile("docs/detailed-plan.md"))
        #expect(PlanFilePathLogic.isPlanFile("PLAN.MD"))
        #expect(PlanFilePathLogic.isPlanFile("./plan.md"))
        #expect(PlanFilePathLogic.isPlanFile("/tmp/project/plan.md"))
        #expect(PlanFilePathLogic.isPlanFile("my-plan-2.md"))
        #expect(PlanFilePathLogic.isPlanFile("plans/todo.txt"))
        #expect(PlanFilePathLogic.isPlanFile("plan://notes.md"))
        #expect(PlanFilePathLogic.isPlanFile("plan://deep/nested-spec.md"))
    }

    @Test("project files are not plan files")
    func projectFiles() {
        #expect(!PlanFilePathLogic.isPlanFile("Sources/Foo.swift"))
        #expect(!PlanFilePathLogic.isPlanFile("Sources/Plan.swift"))
        #expect(!PlanFilePathLogic.isPlanFile("README.md"))
        #expect(!PlanFilePathLogic.isPlanFile("docs/notes.md"))
        #expect(!PlanFilePathLogic.isPlanFile("planet.md"))
        #expect(!PlanFilePathLogic.isPlanFile("planning.md"))
        #expect(!PlanFilePathLogic.isPlanFile("notes.txt"))
        #expect(!PlanFilePathLogic.isPlanFile(""))
        #expect(!PlanFilePathLogic.isPlanFile("/tmp/x/main.swift"))
    }
}
