import Testing
import Foundation
@testable import myCoder

/// Новый проект сразу получает чат со своей вкладкой — и пустой, и с
/// визардом. У проекта с незаконченным визардом на вкладке чата пометка
/// «визард не окончен»; вход в чат возвращает визард с сохранёнными
/// ответами. «Как сломать»: повторное создание, перезапуск (пометка и
/// визард из БД), завершение визарда, чат прошлого проекта в шапке.
@Suite("Вкладка нового проекта")
@MainActor
struct NewProjectTabTests {
    private func makeState() -> (AppState, UserDefaults, String) {
        let defaults = UserDefaults(suiteName: "new-project-tab-\(UUID().uuidString)")!
        return (AppState(defaults: defaults), defaults, makeProjectDir())
    }

    private func makeProjectDir() -> String {
        let path = NSTemporaryDirectory() + "new-project-tab-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return ChatSession.normalizedPath(path)
    }

    /// Ждёт асинхронное восстановление визарда (`restoreSpecWizardGate`).
    private func waitForWizard(_ state: AppState, path: String) async {
        for _ in 0..<50 where state.activeSpecWizardProjectPath != path {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @Test("пустой проект: сразу чат проекта со своей вкладкой, без пометки визарда")
    func plainProjectOpensChatTab() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Plain", path: path)
        state.openNewProjectTab(path: path, mode: .empty)

        let tab = try #require(state.openChatTabs.first)
        #expect(state.openChatTabs.count == 1)
        #expect(tab.directory == path)
        #expect(state.selectedSession?.id == tab.id)
        #expect(!state.isWizardUnfinished(projectPath: path))
        // Чат есть в БД — черновик composer сохраняется и переживает перезапуск.
        #expect(DatabaseBridge.shared.sessionExistence(id: tab.id) == true)
        try DatabaseManager.shared.setSessionDraftText(sessionId: tab.id, text: "черновик")
        #expect(try DatabaseManager.shared.getSessionDraftText(sessionId: tab.id) == "черновик")
    }

    @Test("визард: тоже сразу чат проекта, визард открыт, на вкладке пометка")
    func wizardProjectOpensChatWithMark() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)

        let tab = try #require(state.openChatTabs.first)
        #expect(state.openChatTabs.count == 1)
        #expect(tab.directory == path)
        #expect(state.selectedSession?.id == tab.id)
        #expect(DatabaseBridge.shared.sessionExistence(id: tab.id) == true)
        #expect(state.activeSpecWizardProjectPath == path)
        #expect(state.isWizardUnfinished(projectPath: path))
        // Черновик визарда записан сразу — пометка и визард переживут перезапуск.
        #expect(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: path)?.status == .draft)
    }

    @Test("визард после другого проекта: в шапке чат нового проекта, не прошлого")
    func wizardAfterPlainProjectSelectsNewChat() throws {
        let (state, _, plainPath) = makeState()
        state.createNewProject(name: "Plain", path: plainPath)
        state.openNewProjectTab(path: plainPath, mode: .empty)
        let plainChat = try #require(state.selectedSession)

        let wizPath = makeProjectDir()
        state.createNewProject(name: "Wiz", path: wizPath)
        state.openNewProjectTab(path: wizPath, mode: .wizard)

        #expect(state.selectedSession?.id != plainChat.id)
        #expect(state.selectedSession?.directory == wizPath)
        #expect(state.openChatTabs.count == 2)
        #expect(!state.isWizardUnfinished(projectPath: plainPath))
        #expect(state.isWizardUnfinished(projectPath: wizPath))
    }

    @Test("визард завершён — пометка снимается, чат и вкладка остаются")
    func finishedWizardClearsMark() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        let tabID = try #require(state.openChatTabs.first?.id)

        state.finishSpecWizard(for: path)

        #expect(!state.isWizardUnfinished(projectPath: path))
        #expect(state.openChatTabs.map(\.id) == [tabID])
    }

    @Test("уход в другой чат и клик по вкладке возвращает незаконченный визард")
    func chatTabReturnsToUnfinishedWizard() async throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        let wizardChatID = try #require(state.openChatTabs.first?.id)

        let other = state.createStandaloneSession(title: "other")
        state.registerChatTab(for: other)
        state.selectChatTab(id: other.id)
        #expect(state.selectedWorkspace?.id == ChatSession.standaloneProjectKey)

        state.selectChatTab(id: wizardChatID)
        await waitForWizard(state, path: path)

        #expect(state.selectedSession?.id == wizardChatID)
        #expect(state.activeSpecWizardProjectPath == path)
    }

    @Test("перезапуск: пометка восстанавливается из черновика в БД")
    func markSurvivesRestart() throws {
        let (state, defaults, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)

        let restarted = AppState(defaults: defaults)
        restarted.refreshUnfinishedWizards()

        #expect(restarted.openChatTabs.count == 1)
        #expect(restarted.isWizardUnfinished(projectPath: path))
    }

    @Test("повторный вызов не перезаписывает ответы визарда")
    func repeatedCallKeepsWizardAnswers() throws {
        let (state, _, path) = makeState()
        state.createNewProject(name: "Wiz", path: path)
        state.openNewProjectTab(path: path, mode: .wizard)
        var draft = try #require(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: path))
        draft.goal = "аквариум"
        #expect(DatabaseBridge.shared.saveSpecWizardDraft(draft, projectPath: path))

        state.openNewProjectTab(path: path, mode: .wizard)

        #expect(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: path)?.goal == "аквариум")
    }
}
