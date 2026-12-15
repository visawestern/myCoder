import Foundation
import Testing
@testable import MyCoderCore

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
            openIDs: ["a", "b", "c"], recentIDs: ["a", "b", "c"], selectedID: "b", closingID: "b")
        #expect(result.openIDs == ["a", "c"])
        #expect(result.recentIDs == ["a", "c"])
        #expect(result.nextSelected == "a")
        let last = ProjectTabStripLogic.close(
            openIDs: ["a", "b"], recentIDs: ["a", "b"], selectedID: "b", closingID: "b")
        #expect(last.nextSelected == "a")
        let other = ProjectTabStripLogic.close(
            openIDs: ["a", "b"], recentIDs: ["a", "b"], selectedID: "a", closingID: "b")
        #expect(other.nextSelected == "a")
    }

    /// T1: открытые вкладки, выпавшие из списка недавних (он ограничен
    /// `maxTabs`), не должны теряться при закрытии другой вкладки.
    @Test func closingKeepsOpenTabsMissingFromCappedRecent() {
        let open = (0..<14).map { "p\($0)" }
        let recent = Array(open.reversed().prefix(ProjectTabStripLogic.maxTabs)) // p13…p2
        #expect(!recent.contains("p0") && !recent.contains("p1"))
        let result = ProjectTabStripLogic.close(
            openIDs: open, recentIDs: recent, selectedID: "p13", closingID: "p5")
        #expect(result.openIDs == open.filter { $0 != "p5" })
        #expect(result.recentIDs == recent.filter { $0 != "p5" })
        #expect(result.nextSelected == "p13")
    }

    /// T1: следующая вкладка выбирается только среди ОТКРЫТЫХ, по недавности;
    /// недавний, но закрытый проект не должен «воскресать».
    @Test func nextSelectedIsOpenTabInRecentOrder() {
        let result = ProjectTabStripLogic.close(
            openIDs: ["a", "b", "c"], recentIDs: ["c", "x", "b", "a"],
            selectedID: "c", closingID: "c")
        #expect(result.nextSelected == "b")
        #expect(result.openIDs == ["a", "b"])
        // Открытая вкладка, которой нет в недавних, — запасной вариант.
        let orphan = ProjectTabStripLogic.close(
            openIDs: ["z", "c"], recentIDs: ["c"], selectedID: "c", closingID: "c")
        #expect(orphan.nextSelected == "z")
        #expect(orphan.openIDs == ["z"])
        // Закрытие последней вкладки ничего не выбирает.
        let none = ProjectTabStripLogic.close(
            openIDs: ["c"], recentIDs: ["c", "x"], selectedID: "c", closingID: "c")
        #expect(none.nextSelected == nil)
        #expect(none.openIDs.isEmpty)
    }

    /// T8: повторяющийся id проекта не должен ронять построение вкладок.
    @Test func duplicateWorkspaceIDsDoNotTrap() {
        let projects = [workspace("a", "First"), workspace("a", "Second"), workspace("b", "Beta")]
        let tabs = ProjectTabStripLogic.makeTabs(
            projects: projects, recentIDs: ["a", "b"], openIDs: ["a", "b"])
        #expect(tabs.map(\.id) == ["a", "b"])
        #expect(tabs.first?.name == "First")
    }

    /// T9: имя вкладки «без проекта» локализуется, а не зашито по-русски.
    @Test func standaloneTabNameIsLocalized() {
        let ids = [ChatSession.standaloneProjectKey]
        let custom = ProjectTabStripLogic.makeTabs(
            projects: [], recentIDs: ids, openIDs: ids, standaloneName: "No project")
        #expect(custom.first?.name == "No project")
        let byDefault = ProjectTabStripLogic.makeTabs(projects: [], recentIDs: ids, openIDs: ids)
        #expect(byDefault.first?.name == L.t("No project"))
        #expect(AppLocalization.string(forEnglish: "New chat", language: .russian) == "Новый чат")
        #expect(AppLocalization.string(forEnglish: "New chat", language: .german) == "Neuer Chat")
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
