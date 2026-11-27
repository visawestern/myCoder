import Foundation
import Testing
@testable import myCoder

/// Полоса вкладок проектов: порядок по недавности, закрытие, наследование
/// настроек родительского чата новым чатом того же проекта.
@Suite("Project tab strip")
struct ProjectTabStripLogicTests {

    private func workspace(_ id: String, _ name: String) -> Workspace {
        Workspace(id: id, name: name, path: "/tmp/\(id)")
    }

    @Test func tabsFollowRecentOrderAndCap() {
        let projects = [workspace("a", "Alpha"), workspace("b", "Beta"), workspace("c", "Gamma")]
        let tabs = ProjectTabStripLogic.makeTabs(
            projects: projects, recentIDs: ["c", "a", "b"], openIDs: ["a", "b", "c"])
        #expect(tabs.map(\.id) == ["c", "a", "b"])
        #expect(tabs.first?.name == "Gamma")
        #expect(ProjectTabStripLogic.maxTabs == 12)
    }

    @Test func openingMovesProjectToFront() {
        let order = ProjectTabStripLogic.open(recentIDs: ["a", "b", "c"], id: "b")
        #expect(order == ["b", "a", "c"])
        #expect(ProjectTabStripLogic.open(recentIDs: ["a"], id: "a") == ["a"])
    }

    @Test func closingSelectsNeighbourAndKeepsOrder() {
        let result = ProjectTabStripLogic.close(
            recentIDs: ["a", "b", "c"], selectedID: "b", closingID: "b")
        #expect(result.tabs == ["a", "c"])
        #expect(result.nextSelected == "a")
        let last = ProjectTabStripLogic.close(
            recentIDs: ["a", "b"], selectedID: "b", closingID: "b")
        #expect(last.nextSelected == "a")
        let other = ProjectTabStripLogic.close(
            recentIDs: ["a", "b"], selectedID: "a", closingID: "b")
        #expect(other.nextSelected == "a")
    }

    @Test func newChatInheritsParentProjectAndSettings() {
        var parent = ChatSession(id: "p", title: "Parent", messages: [], isActive: true,
                                 createdAt: Date(), updatedAt: Date(), directory: "/tmp/project",
                                 branch: "main", modelID: "qwen", providerID: "local")
        parent.sessionGoal = "goal"
        let inherited = ProjectTabStripLogic.inheritance(from: parent)
        #expect(inherited.directory == "/tmp/project")
        #expect(inherited.branch == "main")
        #expect(inherited.modelID == "qwen")
        #expect(inherited.providerID == "local")
        #expect(ProjectTabStripLogic.canChangeBeforeFirstMessage)
    }

    @Test func standaloneTabIsFirstClass() {
        let tabs = ProjectTabStripLogic.makeTabs(
            projects: [], recentIDs: [ChatSession.standaloneProjectKey],
            openIDs: [ChatSession.standaloneProjectKey])
        #expect(tabs.count == 1)
        #expect(tabs[0].id == ChatSession.standaloneProjectKey)
    }
}
