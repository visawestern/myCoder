import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Визард привязан к своему чату: он виден, только пока выбран этот чат (или
/// чат, поверх которого его явно открыли). Раньше визард держался глобальным
/// флагом проекта и висел поверх ЛЮБОГО чата этого проекта, а вход в проект
/// асинхронно взводил его снова.
/// «Как сломать»: соседний чат проекта, «+», вкладка/сайдбар, другой проект и
/// обратно, перезапуск, удаление чата визарда, «Задачи проекта», старые
/// визарды без чата, асинхронное восстановление после перехода.
@Suite("Показ визарда только в его чате")
@MainActor
struct SpecWizardPresentationTests {
    // MARK: - чистая логика

    @Test("показ: только при совпадении проекта и чата-хозяина")
    func presentedPathRule() {
        let p = "/proj"
        #expect(SpecWizardPresentationLogic.presentedPath(
            activePath: p, hostSessionID: "w", selectedWorkspacePath: p, selectedSessionID: "w") == p)
        #expect(SpecWizardPresentationLogic.presentedPath(
            activePath: p, hostSessionID: "w", selectedWorkspacePath: p, selectedSessionID: "other") == nil)
        #expect(SpecWizardPresentationLogic.presentedPath(
            activePath: p, hostSessionID: "w", selectedWorkspacePath: "/else", selectedSessionID: "w") == nil)
        #expect(SpecWizardPresentationLogic.presentedPath(
            activePath: nil, hostSessionID: nil, selectedWorkspacePath: p, selectedSessionID: nil) == nil)
        // Старый визард без чата живёт на стартовом экране проекта.
        #expect(SpecWizardPresentationLogic.presentedPath(
            activePath: p, hostSessionID: nil, selectedWorkspacePath: p + "/", selectedSessionID: nil) == p)
    }

    @Test("незаконченные визарды: только связи с черновиком в статусе draft")
    func unfinishedChatsRule() {
        let links = ["/a": "chat-a", "/b": "chat-b", "/c": "chat-c"]
        let result = SpecWizardPresentationLogic.unfinishedChats(links: links) { $0 != "/b" }
        #expect(result == ["/a": "chat-a", "/c": "chat-c"])
    }

    // MARK: - поведение

    private func makeState() -> (AppState, UserDefaults) {
        let defaults = TestDefaults("wizard-presentation")
        return (AppState(defaults: defaults), defaults)
    }

    private func makeProjectDir() -> String {
        let path = NSTemporaryDirectory() + "wizard-presentation-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return ChatSession.normalizedPath(path)
    }

    /// Даёт отработать асинхронному восстановлению визарда при входе в проект.
    private func settle() async {
        for _ in 0..<8 { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    private func wizardProject(_ state: AppState) throws -> (path: String, chatID: String) {
        let path = makeProjectDir()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        return (path, try #require(state.selectedSession?.id))
    }

    @Test("чат визарда: визард показан")
    func wizardChatShowsWizard() async throws {
        let (state, _) = makeState()
        let wiz = try wizardProject(state)
        await settle()
        #expect(state.presentedSpecWizardPath == wiz.path)
        #expect(state.isWizardChat(id: wiz.chatID))
    }

    @Test("соседний чат того же проекта: визард скрыт и не всплывает после восстановления")
    func siblingChatHidesWizard() async throws {
        let (state, _) = makeState()
        let wiz = try wizardProject(state)
        let workspace = try #require(state.selectedWorkspace)
        let sibling = state.createProjectSession(in: workspace, title: "sibling")
        state.registerChatTab(for: sibling)

        state.selectChatTab(id: sibling.id)
        await settle()

        #expect(state.selectedSession?.id == sibling.id)
        #expect(state.presentedSpecWizardPath == nil)
        #expect(!state.isWizardChat(id: sibling.id))
        #expect(state.isWizardUnfinished(projectPath: wiz.path), "визард не завершён — только скрыт")
    }

    @Test("«+» в проекте визарда: стартовый экран без визарда")
    func newChatHidesWizard() async throws {
        let (state, _) = makeState()
        _ = try wizardProject(state)

        state.newChatFromTitlebar()
        await settle()

        #expect(state.selectedSession == nil)
        #expect(state.presentedSpecWizardPath == nil)
    }

    @Test("другой проект и обратно во вкладку визарда: визард снова показан")
    func returnToWizardChatShowsAgain() async throws {
        let (state, _) = makeState()
        let wiz = try wizardProject(state)
        let plainPath = makeProjectDir()
        state.createNewProject(name: "Plain", path: plainPath)
        state.openNewProjectTab(path: plainPath, mode: .empty)
        await settle()
        #expect(state.presentedSpecWizardPath == nil)

        state.selectChatTab(id: wiz.chatID)
        await settle()

        #expect(state.selectedSession?.id == wiz.chatID)
        #expect(state.presentedSpecWizardPath == wiz.path)
    }

    @Test("обычный чат проекта визарда после ухода и возврата — визард не всплывает")
    func siblingAfterRoundTripStaysChat() async throws {
        let (state, _) = makeState()
        _ = try wizardProject(state)
        let workspace = try #require(state.selectedWorkspace)
        let sibling = state.createProjectSession(in: workspace, title: "sibling")
        state.registerChatTab(for: sibling)
        let solo = state.createStandaloneSession(title: "solo")
        state.registerChatTab(for: solo)

        state.selectChatTab(id: solo.id)
        await settle()
        state.selectChatTab(id: sibling.id)
        await settle()

        #expect(state.presentedSpecWizardPath == nil)
    }

    @Test("перезапуск: связь чата с визардом сохраняется, вход в чат показывает визард")
    func linkSurvivesRestart() async throws {
        let (state, defaults) = makeState()
        let wiz = try wizardProject(state)

        let restarted = AppState(defaults: defaults)
        // Проект уже есть в реестре; createNewProject стёр бы черновик визарда.
        _ = restarted.addWorkspace(path: wiz.path)
        restarted.refreshUnfinishedWizards()
        #expect(restarted.isWizardChat(id: wiz.chatID))

        restarted.selectChatTab(id: wiz.chatID)
        await settle()
        #expect(restarted.presentedSpecWizardPath == wiz.path)
    }

    @Test("удаление чата визарда снимает связь и пометку")
    func deletingWizardChatForgetsLink() async throws {
        let (state, defaults) = makeState()
        let wiz = try wizardProject(state)

        state.deleteSessionInDatabaseUI(id: wiz.chatID)
        await settle()

        #expect(!state.isWizardChat(id: wiz.chatID))
        #expect(state.presentedSpecWizardPath == nil)
        #expect(WizardChatLinkStore.links(defaults: defaults)[wiz.path] == nil)
        // Визард не «переезжает» на стартовый экран проекта и после перезапуска.
        let workspace = try #require(state.workspaces.first { ChatSession.normalizedPath($0.path) == wiz.path })
        state.startNewTask(in: workspace)
        await settle()
        #expect(state.presentedSpecWizardPath == nil)
        #expect(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: wiz.path)?.status == .forced)
    }

    @Test("завершение визарда: связь снята, чат остаётся обычным чатом")
    func finishForgetsLink() async throws {
        let (state, defaults) = makeState()
        let wiz = try wizardProject(state)

        state.finishSpecWizard(for: wiz.path)
        await settle()

        #expect(state.presentedSpecWizardPath == nil)
        #expect(!state.isWizardChat(id: wiz.chatID))
        #expect(state.selectedSession?.id == wiz.chatID)
        #expect(WizardChatLinkStore.links(defaults: defaults)[wiz.path] == nil)
    }

    @Test("«Задачи проекта» из соседнего чата ведут в чат незаконченного визарда")
    func projectTasksOpensWizardChat() async throws {
        let (state, _) = makeState()
        let wiz = try wizardProject(state)
        let workspace = try #require(state.selectedWorkspace)
        let sibling = state.createProjectSession(in: workspace, title: "sibling")
        state.selectSession(sibling)
        await settle()

        state.openSpecWizard(for: wiz.path)
        await settle()

        #expect(state.selectedSession?.id == wiz.chatID)
        #expect(state.presentedSpecWizardPath == wiz.path)
    }

    @Test("«Задачи проекта» без чата визарда: поверх текущего чата до перехода, назад не всплывает")
    func explicitOpenLastsUntilNavigation() async throws {
        let (state, _) = makeState()
        let path = makeProjectDir()
        state.createNewProject(name: "Done", path: path)
        state.openNewProjectTab(path: path, mode: .empty)
        let chatA = try #require(state.selectedSession)
        let workspace = try #require(state.selectedWorkspace)
        let chatB = state.createProjectSession(in: workspace, title: "B")
        _ = DatabaseBridge.shared.saveSpecWizardDraft(SpecWizardDraft(status: .complete), projectPath: path)

        state.openSpecWizard(for: path)
        #expect(state.presentedSpecWizardPath == path)

        state.selectSession(chatB)
        await settle()
        #expect(state.presentedSpecWizardPath == nil)

        state.selectSession(chatA)
        await settle()
        #expect(state.presentedSpecWizardPath == nil, "доска задач не всплывает сама при возврате")
    }

    @Test("старый визард без чата: на стартовом экране показан, в чате проекта — нет")
    func legacyWizardOnlyOnStartScreen() async throws {
        let (state, _) = makeState()
        let path = makeProjectDir()
        let workspace = try #require(state.addWorkspace(path: path))
        _ = DatabaseBridge.shared.saveSpecWizardDraft(SpecWizardDraft(status: .draft), projectPath: path)
        let chat = state.createProjectSession(in: workspace, title: "old chat")

        state.startNewTask(in: workspace)
        await settle()
        #expect(state.presentedSpecWizardPath == path)

        state.selectSession(chat)
        await settle()
        #expect(state.presentedSpecWizardPath == nil)
    }
}
