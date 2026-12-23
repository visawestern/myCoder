import Testing
import MyCoderCore
import MyCoderUI

@Suite("Project navigation branch")
struct ProjectNavigationBranchTests {
    @Test("A → B → C retains both previous projects")
    func linearVisitsRetainPast() throws {
        let a = workspace("A")
        let b = workspace("B")
        let c = workspace("C")
        let first = try #require(ProjectNavigationBranch.visit(a, in: [], at: -1))
        let second = try #require(ProjectNavigationBranch.visit(b, in: first.history, at: first.index))
        let third = try #require(ProjectNavigationBranch.visit(c, in: second.history, at: second.index))
        #expect(third.history == [a, b, c])
        #expect(third.index == 2)
    }

    @Test("A different choice after going back replaces only the forward branch")
    func replacesForwardBranchOnly() throws {
        let a = workspace("A")
        let b = workspace("B")
        let c = workspace("C")
        let d = workspace("D")
        let visit = try #require(ProjectNavigationBranch.visit(d, in: [a, b, c], at: 1))
        #expect(visit.history == [a, b, d])
        #expect(visit.index == 2)
    }

    @Test("Choosing the former last project advances the cursor")
    func formerTailBecomesCurrentAgain() throws {
        let a = workspace("A")
        let b = workspace("B")
        let c = workspace("C")
        let visit = try #require(ProjectNavigationBranch.visit(c, in: [a, b, c], at: 1))
        #expect(visit.history == [a, b, c])
        #expect(visit.index == 2)
    }

    @Test("Selecting the current project leaves its forward branch intact")
    func reselectingCurrentPreservesForwardVisits() throws {
        let a = workspace("A")
        let b = workspace("B")
        let c = workspace("C")
        #expect(ProjectNavigationBranch.visit(b, in: [a, b, c], at: 1)?.index == nil)
        var renamed = b
        renamed.path = "/fixture/renamed-B"
        let visit = try #require(ProjectNavigationBranch.visit(renamed, in: [a, b, c], at: 1))
        #expect(visit.history == [a, renamed, c])
        #expect(visit.index == 1)
    }

    private func workspace(_ id: String) -> Workspace {
        Workspace(id: id, name: id, path: "/fixture/\(id)")
    }
}
