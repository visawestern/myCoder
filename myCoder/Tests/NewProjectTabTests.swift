import Testing
import Foundation
@testable import myCoder

/// Новый проект сразу получает вкладку: обычный — чат «Новый чат» (его
/// черновик сохраняется в БД), с визардом — вкладку визарда, которая
/// возвращает в визард с сохранёнными ответами и исчезает по его завершении.
/// «Как сломать»: повторное создание, старые вкладки без поля kind, чистка
/// вкладок (визард не чат — БД чатов о нём не знает), закрытие, завершение.
@Suite("Вкладка нового проекта")
@MainActor
struct NewProjectTabTests {
    private func makeState() -> (AppState, UserDefaults, String) {
        let defaults = UserDefaults(suiteName: "new-project-tab-\(UUID().uuidString)")!
        let path = NSTemporaryDirectory() + "new-project-tab-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return (AppState(defaults: defaults), defaults, ChatSession.normalizedPath(path))
    }

    @Test("обычный проект: сразу открыт чат проекта со своей вкладкой")
    func plainProjectOpensChatTab() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Plain", path: path)
        state.openNewProjectTab(path: path, mode: .empty)

        let tab = try #require(state.openChatTabs.first)
        #expect(state.openChatTabs.count == 1)
        #expect(tab.kind == .chat)
        #expect(tab.directory == path)
        #expect(state.selectedSession?.id == tab.id)
        #expect(state.selectedChatTabID == tab.id)
        // Чат есть в БД — значит черновик composer сохраняется и переживает перезапуск.
        #expect(DatabaseBridge.shared.sessionExistence(id: tab.id) == true)
        try DatabaseManager.shared.setSessionDraftText(sessionId: tab.id, text: "черновик")
        #expect(try DatabaseManager.shared.getSessionDraftText(sessionId: tab.id) == "черновик")
    }

    @Test("визард: вкладка визарда выбрана и открывает визард этого проекта")
    func wizardProjectOpensWizardTab() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)

        let tab = try #require(state.openChatTabs.first)
        #expect(state.openChatTabs.count == 1)
        #expect(tab.kind == .wizard)
        #expect(tab.id == ChatTabStripLogic.wizardTabID(projectPath: path))
        #expect(state.activeSpecWizardProjectPath == path)
        #expect(state.selectedChatTabID == tab.id)
        #expect(state.selectedSession == nil)
    }

    @Test("визард: уход в другой чат и клик по вкладке возвращает визард")
    func wizardTabReturnsToWizard() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        let wizardID = try #require(state.openChatTabs.first?.id)

        let other = state.createStandaloneSession(title: "other")
        state.registerChatTab(for: other)
        state.selectChatTab(id: other.id)
        // Клик по вкладке чата без проекта уводит из проекта с визардом.
        #expect(state.selectedChatTabID == other.id)
        #expect(state.selectedWorkspace?.id == ChatSession.standaloneProjectKey)

        state.selectChatTab(id: wizardID)

        #expect(state.selectedWorkspace.map { ChatSession.normalizedPath($0.path) } == path)
        #expect(state.activeSpecWizardProjectPath == path)
        #expect(state.selectedChatTabID == wizardID)
    }

    @Test("визард после другого проекта: чат прошлого проекта не остаётся выбранным")
    func wizardAfterPlainProjectClearsChat() throws {
        let (state, _, plainPath) = makeState()
        state.createNewProject(name: "Plain", path: plainPath)
        state.openNewProjectTab(path: plainPath, mode: .empty)
        #expect(state.selectedSession != nil)

        let wizPath = ChatSession.normalizedPath(NSTemporaryDirectory() + "wiz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: wizPath, withIntermediateDirectories: true)
        state.createNewProject(name: "Wiz", path: wizPath)
        state.openNewProjectTab(path: wizPath, mode: .wizard)

        #expect(state.selectedSession == nil)
        #expect(state.selectedChatTabID == ChatTabStripLogic.wizardTabID(projectPath: wizPath))
        #expect(state.openChatTabs.count == 2)
    }

    @Test("визард завершён — его вкладка закрывается сама")
    func finishedWizardDropsTab() {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)

        state.finishSpecWizard(for: path)

        #expect(!state.openChatTabs.contains { $0.kind == .wizard })
    }

    @Test("повторный вызов не дублирует вкладку визарда")
    func wizardTabNotDuplicated() {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        state.openNewProjectTab(path: path, mode: .wizard)
        #expect(state.openChatTabs.count == 1)
    }

    @Test("чистка удалённых чатов не трогает вкладку визарда живого проекта")
    func pruneKeepsWizardTab() {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)

        state.pruneDeletedChatTabs()

        #expect(state.openChatTabs.map(\.kind) == [.wizard])
    }

    @Test("вкладки, сохранённые до появления kind, читаются как чаты")
    func legacyTabsDecodeAsChats() {
        let legacy = #"[{"id":"a","title":"t","directory":"/p"}]"#.data(using: .utf8)
        let tabs = ChatTabStripLogic.decode(legacy)
        #expect(tabs.map(\.kind) == [.chat])
        #expect(ChatTabStripLogic.decode(ChatTabStripLogic.encode(tabs)) == tabs)
    }
}
