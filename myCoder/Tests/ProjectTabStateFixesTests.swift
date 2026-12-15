import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport

/// Регрессии состояния полосы вкладок проектов (AppState + REST):
/// закрытие при >12 открытых вкладках, выбор неоткрытой вкладки, вкладка
/// «без проекта» и сохранение наследованных настроек нового чата в базе.
@MainActor
@Suite("Project tab strip — state fixes", .serialized)
struct ProjectTabStateFixesTests {

    private func state(_ workspaces: [Workspace]) -> AppState {
        let appState = AppState(defaults: UserDefaults(suiteName: "tabs-fix-\(UUID().uuidString)")!)
        appState.workspaces = workspaces
        return appState
    }

    private func makeProjectDir() throws -> URL {
        try TestDatabaseScratch.directory("tabs-fix-project")
    }

    /// T1: 14 открытых вкладок, недавние ограничены 12 — закрытие одной не
    /// должно терять самые старые открытые вкладки.
    @Test func closingTabKeepsOpenTabsBeyondRecentCap() {
        let projects = (0..<14).map { Workspace(id: "p\($0)", name: "P\($0)", path: "/tmp/p\($0)") }
        let appState = state(projects)
        for project in projects { appState.openProjectTab(id: project.id) }
        #expect(appState.openProjectTabIDs.count == 14)
        #expect(appState.recentProjectTabIDs.count == ProjectTabStripLogic.maxTabs)
        #expect(!appState.recentProjectTabIDs.contains("p0"))

        appState.closeProjectTab(id: "p7")
        #expect(appState.openProjectTabIDs == projects.map(\.id).filter { $0 != "p7" })
        #expect(!appState.recentProjectTabIDs.contains("p7"))
        #expect(appState.selectedWorkspace?.id == "p13")
    }

    /// T1: закрытие выбранной вкладки выбирает открытую по недавности, а не
    /// просто недавний (возможно, закрытый) проект.
    @Test func closingSelectedTabPicksOpenNeighbour() {
        let appState = state([
            Workspace(id: "a", name: "A", path: "/tmp/a"),
            Workspace(id: "b", name: "B", path: "/tmp/b"),
            Workspace(id: "c", name: "C", path: "/tmp/c")
        ])
        appState.openProjectTab(id: "a")
        appState.openProjectTab(id: "b")
        appState.openProjectTab(id: "c")
        appState.closeProjectTab(id: "b")
        let next = appState.closeProjectTab(id: "c")
        #expect(next == "a")
        #expect(appState.openProjectTabIDs == ["a"])
        #expect(appState.selectedWorkspace?.id == "a")
    }

    /// T2: выбор неоткрытой вкладки открывает её сразу, а не «внезапно»
    /// после следующего закрытия.
    @Test func selectingNonOpenTabOpensIt() throws {
        let appState = state([
            Workspace(id: "a", name: "A", path: "/tmp/a"),
            Workspace(id: "b", name: "B", path: "/tmp/b"),
            Workspace(id: "c", name: "C", path: "/tmp/c")
        ])
        appState.openProjectTab(id: "a")
        appState.openProjectTab(id: "c")
        #expect(appState.selectProjectTab(id: "b"))
        #expect(appState.openProjectTabIDs == ["a", "c", "b"])
        #expect(appState.selectedWorkspace?.id == "b")

        appState.closeProjectTab(id: "c")
        #expect(appState.openProjectTabIDs == ["a", "b"])

        // Неизвестный id отклоняется без изменения состояния.
        #expect(!appState.selectProjectTab(id: "ghost"))
        #expect(appState.openProjectTabIDs == ["a", "b"])
        #expect(!appState.recentProjectTabIDs.contains("ghost"))
        #expect(appState.selectedWorkspace?.id == "b")
    }

    /// T2: REST `tabs.select` с неизвестным id — ошибка, а не тихий no-op.
    @Test func selectActionRejectsUnknownTab() async throws {
        let appState = state([Workspace(id: "a", name: "A", path: "/tmp/a")])
        let router = AppActionRouter.shared
        let ok = try await router.perform(action: "tabs.select", params: ["id": "a"], appState: appState)
        #expect(ok["ok"] as? Bool == true)
        #expect(appState.openProjectTabIDs == ["a"])
        await #expect(throws: (any Error).self) {
            _ = try await router.perform(action: "tabs.select", params: ["id": "ghost"], appState: appState)
        }
    }

    /// T5: вкладка «без проекта» выбирает синтетический standalone-workspace,
    /// и новый чат из неё создаётся без проекта, а не в предыдущем проекте.
    @Test func standaloneTabSelectsStandaloneWorkspace() throws {
        let dir = try makeProjectDir()
        defer { TestDatabaseScratch.cleanup(dir) }
        let appState = state([Workspace(id: "a", name: "A", path: dir.path)])
        appState.openProjectTab(id: "a")
        #expect(appState.selectedWorkspace?.id == "a")

        appState.selectProjectTab(id: ChatSession.standaloneProjectKey)
        #expect(appState.selectedWorkspace?.id == ChatSession.standaloneProjectKey)

        let chatID = try #require(appState.newChatFromProjectTab(
            id: ChatSession.standaloneProjectKey, parentSessionID: nil))
        defer { _ = DatabaseBridge.shared.deleteSession(id: chatID) }
        let chat = try #require(appState.sessions.first { $0.id == chatID })
        #expect(chat.directory == ChatSession.standaloneProjectKey)
        let rows = try DatabaseManager.shared.getSessionsByProject(projectId: ChatSession.standaloneProjectKey)
        #expect(rows.contains { $0.id == chatID })
        let projectRows = try DatabaseManager.shared.getSessionsByProject(
            projectId: ChatSession.normalizedPath(dir.path))
        #expect(!projectRows.contains { $0.id == chatID })
    }

    /// T3 + T9: наследованные папка/ветка/провайдер/модель записываются в базу
    /// (переживают перезапуск) и попадают в кэш сайдбара; заголовок нового
    /// чата локализован.
    @Test func newChatInheritancePersistsToDatabase() throws {
        let dir = try makeProjectDir()
        defer { TestDatabaseScratch.cleanup(dir) }
        let workspace = Workspace(id: "a", name: "A", path: dir.path, branch: "main")
        let appState = state([workspace])
        // Провайдер совпадает с текущим: `selectSession` → `restoreSelection`
        // при смене на провайдера без списка моделей сам обнуляет модель
        // (отдельное поведение выбора модели, не вкладок).
        appState.selectedModel = "workspace-default-model"
        appState.selectedProviderID = "local-llm"
        appState.openProjectTab(id: "a")

        let parentDir = dir.path
        let parent = ChatSession(
            id: "parent-\(UUID().uuidString)", title: "Parent", messages: [], isActive: true,
            createdAt: Date(), updatedAt: Date(), directory: parentDir,
            branch: "feature/tabs", modelID: "qwen-coder", providerID: "local-llm")
        appState.sessions.insert(parent, at: 0)

        let chatID = try #require(appState.newChatFromProjectTab(id: "a", parentSessionID: parent.id))
        defer { _ = DatabaseBridge.shared.deleteSession(id: chatID) }

        let rows = try DatabaseManager.shared.getSessionsByProject(
            projectId: ChatSession.normalizedPath(dir.path))
        let row = try #require(rows.first { $0.id == chatID })
        #expect(row.directory == parentDir)
        #expect(row.branch == "feature/tabs")
        #expect(row.modelId == "qwen-coder")
        #expect(row.providerId == "local-llm")
        #expect(row.title.hasPrefix(L.t("New chat")))

        let sidebar = try #require(appState.sidebarProjectSessions["a"]?.first { $0.id == chatID })
        #expect(sidebar.branch == "feature/tabs")
        #expect(sidebar.modelID == "qwen-coder")
        #expect(sidebar.providerID == "local-llm")
        #expect(appState.selectedSession?.id == chatID)
        #expect(appState.selectedSession?.modelID == "qwen-coder")
    }
}
