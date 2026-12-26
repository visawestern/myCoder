import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport
import MyCoderTestSupport

/// Покрытие `AppState+Projects`: addWorkspace (новый путь → id = каноничный
/// путь + регистрация в БД; повторный вызов → тот же workspace без дубля;
/// нормализация пути), createNewProject (чистка драфта/эвикт wizard),
/// restoreSpecWizardGate (standalone-guard, живой драфт → открытие мастера,
/// отклонённый путь, non-draft → закрытие), beginProjectCreation,
/// openSpecWizard/finishSpecWizard, startSpecNodeCoding (workspace не найден
/// → errorMessage + nil), openSpecNodeChat (нет связи → errorMessage + nil).
@MainActor
@Suite("AppState — проекты и мастер спека", .serialized)
struct AppStateProjectsTests {

    private func tempProjectRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-proj-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("proj"))
    }

    // MARK: - addWorkspace

    @Test("addWorkspace: новый путь — регистрация в БД, id = путь")
    func addWorkspaceNew() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let workspace = try #require(state.addWorkspace(path: root.path))
        #expect(workspace.path == root.path)
        #expect(workspace.id == ProjectIdentityLogic.projectID(for: root.path))
        #expect(state.workspaces.map(\.id).contains(workspace.id))
        #expect(state.selectedWorkspace?.id == workspace.id)
        // База знает проект (sidebar/Storage читают таблицу projects).
        #expect(DatabaseBridge.shared.loadProjects().contains { $0.id == workspace.id })
    }

    @Test("addWorkspace: повторный вызов — тот же workspace без дубля")
    func addWorkspaceIdempotent() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try #require(state.addWorkspace(path: root.path))
        let second = try #require(state.addWorkspace(path: root.path))
        #expect(first.id == second.id)
        #expect(state.workspaces.count == 1, "дубля нет")
    }

    @Test("addWorkspace: завершающий слэш — тот же workspace (нормализация)")
    func addWorkspaceNormalizes() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let first = try #require(state.addWorkspace(path: root.path))
        let second = try #require(state.addWorkspace(path: root.path + "/"))
        #expect(first.id == second.id)
        #expect(state.workspaces.count == 1)
    }

    // MARK: - createNewProject

    @Test("createNewProject: имя в БД, драфт мастера очищен")
    func createNewProject() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        // Старый драфт на этом пути.
        DatabaseBridge.shared.saveSpecWizardDraft(
            SpecWizardDraft(), projectPath: root.path)

        state.createNewProject(name: "My Project", path: root.path)

        #expect(state.selectedWorkspace?.path == root.path)
        #expect(DatabaseBridge.shared.loadProjects().contains {
            $0.id == ProjectIdentityLogic.projectID(for: root.path)
        })
        // Драфт вычищен.
        #expect(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: root.path) == nil)
    }

    // MARK: - bindSessionToProject

    @Test("bindSessionToProject: к уже существующему другому проекту — без краша (F-AMT-1)")
    func bindToExistingOtherProject() throws {
        let state = makeState()
        let rootA = try tempProjectRoot()
        let rootB = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: rootA) }
        defer { try? FileManager.default.removeItem(at: rootB) }

        let workspaceA = try #require(state.addWorkspace(path: rootA.path))
        _ = state.addWorkspace(path: rootB.path)
        state.selectWorkspace(workspaceA)
        let sessionID = try #require(state.createLocalSessionForSend(title: "s"))
        #expect(state.sessions.contains { $0.id == sessionID })

        // createNewProject -> addWorkspace -> selectWorkspace(B) синхронно
        // очищает sessions: индекс из старого массива использовать нельзя.
        let bound = state.bindSessionToProject(sessionID: sessionID, path: rootB.path)
        #expect(bound == ChatSession.normalizedPath(rootB.path))
        #expect(DatabaseBridge.shared.sessionExists(id: sessionID))
    }

    @Test("bindSessionToProject: существующий проект сохраняет драфт мастера и выбранный чат (F38)")
    func bindToExistingKeepsDraftAndSelection() throws {
        let state = makeState()
        let rootA = try tempProjectRoot()
        let rootB = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: rootA) }
        defer { try? FileManager.default.removeItem(at: rootB) }

        let workspaceA = try #require(state.addWorkspace(path: rootA.path))
        _ = state.addWorkspace(path: rootB.path)
        DatabaseBridge.shared.saveSpecWizardDraft(
            SpecWizardDraft(status: .draft), projectPath: rootB.path)
        state.selectWorkspace(workspaceA)
        let sessionID = try #require(state.createLocalSessionForSend(title: "s"))

        _ = state.bindSessionToProject(sessionID: sessionID, path: rootB.path)
        #expect(DatabaseBridge.shared.loadSpecWizardDraft(projectPath: rootB.path) != nil)
        #expect(state.selectedSession?.id == sessionID)
    }

    // MARK: - wizard gate

    @Test("restoreSpecWizardGate: standalone workspace — guard no-op")
    func gateStandalone() {
        let state = makeState()
        let restoration = state.restoreSpecWizardGate(for: state.standaloneWorkspace)
        #expect(restoration == nil)
        #expect(state.activeSpecWizardProjectPath == nil)
    }

    @Test("restoreSpecWizardGate: живой драфт → мастер открыт")
    func gateLiveDraft() async throws {
        try await withGateFixture(.draft) { state, workspace in
            let restoration = try #require(state.restoreSpecWizardGate(for: workspace))
            await restoration.value
            #expect(state.activeSpecWizardProjectPath == workspace.path)
        }
    }

    @Test("restoreSpecWizardGate: отклонённый путь — gate молчит")
    func gateDismissed() async throws {
        try await withGateFixture(.draft) { state, workspace in
            state.dismissedSpecWizardPaths.insert(workspace.path)
            let restoration = try #require(state.restoreSpecWizardGate(for: workspace))
            await restoration.value
            #expect(state.activeSpecWizardProjectPath == nil, "отклонённый путь не открывает мастер")
        }
    }

    @Test("restoreSpecWizardGate: complete-драфт закрывает уже открытый мастер")
    func gateCompleteDraft() async throws {
        try await withGateFixture(.complete) { state, workspace in
            state.presentSpecWizard(path: workspace.path, over: "fixture-chat")
            let restoration = try #require(state.restoreSpecWizardGate(for: workspace))
            await restoration.value
            #expect(state.activeSpecWizardProjectPath == nil)
            #expect(state.specWizardHostSessionID == nil)
        }
    }

    /// - Input: draft status and the scenario to run against the fixture.
    /// - Output: an isolated, selected project with a verified stored draft.
    /// - What: leaves scheduling to the test's single explicit restoration.
    /// - Dependencies: TestDefaults, DatabaseBridge, ProjectDatabaseManager.
    private func withGateFixture(
        _ status: SpecWizardDraft.Status,
        _ scenario: (AppState, Workspace) async throws -> Void
    ) async throws {
        let root = try tempProjectRoot()
        let path = ChatSession.normalizedPath(root.path)
        let home = root.appendingPathComponent("fixture-home", isDirectory: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: path, homeDirectory: home)
            try? FileManager.default.removeItem(at: root)
        }
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        let state = AppState(defaults: TestDefaults("project-wizard-gate"), databaseBridge: bridge)
        let workspace = Workspace(id: ProjectIdentityLogic.projectID(for: path), name: "Fixture", path: path)
        state.updateSettings { $0.indexRepositories = false }
        // addWorkspace/selectWorkspace would queue a second, unobserved restoration.
        state.selectedWorkspace = workspace
        try #require(bridge.saveSpecWizardDraft(SpecWizardDraft(status: status), projectPath: path))
        try await scenario(state, workspace)
    }

    // MARK: - wizard transitions

    @Test("beginProjectCreation/openSpecWizard/finishSpecWizard")
    func wizardTransitions() {
        let state = makeState()
        state.beginProjectCreation(mode: .wizard)
        #expect(state.showProjectCreation == true)
        #expect(state.projectCreationMode == .wizard)

        state.openSpecWizard(for: "/tmp/proj/")
        #expect(state.activeSpecWizardProjectPath == ChatSession.normalizedPath("/tmp/proj/"))
        #expect(state.dismissedSpecWizardPaths.isEmpty)

        state.finishSpecWizard(for: "/tmp/proj/")
        #expect(state.dismissedSpecWizardPaths.contains(ChatSession.normalizedPath("/tmp/proj/")))
        #expect(state.activeSpecWizardProjectPath == nil, "финиш гасит открытый мастер")
    }

    // MARK: - node coding guard

    @Test("startSpecNodeCoding: workspace не найден — errorMessage + nil")
    func startCodingWithoutWorkspace() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try TestDatabaseScratch.manager(forProjectPath: root.path)
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        let node = ProjectSpecNode(
            id: "n1", projectID: "p", revisionID: "r", externalKey: "TASK-1",
            title: "Задача", description: "", kind: "task", status: "todo",
            sortOrder: 0, acceptanceCriteriaJSON: nil, createdAt: 0, updatedAt: 0)

        let chat = state.startSpecNodeCoding(wizard: wizard, node: node)
        #expect(chat == nil)
        #expect(wizard.errorMessage == "Project workspace not found")
    }

    @Test("openSpecNodeChat: связи с чатом нет — errorMessage + nil")
    func openNodeChatWithoutLink() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try TestDatabaseScratch.manager(forProjectPath: root.path)
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        let chat = state.openSpecNodeChat(wizard: wizard, nodeID: "n1")
        #expect(chat == nil)
        #expect(wizard.errorMessage == "Coding chat not found")
    }

    // MARK: - happy-пути node coding (spec-стор в проектной БД)

    /// Проект + ревизия спецификации + один runnable-узел в его store.
    @discardableResult
    private func seedSpecNode(root: String, key: String = "TASK-1",
                              status: String = "pending") throws -> (db: ProjectDatabaseManager, node: ProjectSpecNode, revisionID: String) {
        ProjectDatabaseManager.evictProject(projectPath: root)
        let db = try TestDatabaseScratch.manager(forProjectPath: root)
        let projectID = ProjectIdentityLogic.projectID(for: root)
        let revision = try db.makeSpecStore().appendRevision(
            projectID: projectID, contentMarkdown: "# Spec\n\nДелай дело.",
            summary: nil, source: "wizard", parentRevisionID: nil,
            createdAt: Int64(Date().timeIntervalSince1970))
        let node = ProjectSpecNode(
            id: projectID + "-" + key, projectID: projectID,
            revisionID: revision.id, externalKey: key,
            title: "Задача \(key)", description: "Описание",
            kind: "task", status: status, sortOrder: 0,
            acceptanceCriteriaJSON: nil,
            createdAt: Int64(Date().timeIntervalSince1970),
            updatedAt: Int64(Date().timeIntervalSince1970))
        try db.makeSpecStore().insertDecomposition(nodes: [node], edges: [])
        return (db, node, revision.id)
    }

    @Test("startSpecNodeCoding: happy — чат создан, связь, prompt в pending")
    func startCodingHappyPath() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let workspace = try #require(state.addWorkspace(path: root.path))
        let (db, node, _) = try seedSpecNode(root: root.path)
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        let chat = try #require(state.startSpecNodeCoding(wizard: wizard, node: node))
        #expect(state.sessions.contains { $0.id == chat.id }, "чат в списке")
        #expect(state.selectedSession?.id == chat.id, "чат выбран")
        #expect(chat.directory == workspace.path)
        // Узел запущен и связан с этим чатом.
        #expect(wizard.nodes.first?.status == "running")
        #expect(wizard.nodeSessions(for: node.id).last?.sessionID == chat.id)
        // Промпт ждёт выдачи после загрузки истории (ChatPanelView).
        #expect(state.pendingSpecNodePrompt?.sessionID == chat.id)
        #expect(state.pendingSpecNodePrompt?.text.isEmpty == false)
        // Мастер закрыт: путь в отклонённых.
        #expect(state.dismissedSpecWizardPaths.contains(root.path))
        // Заметка finishWizard допустима: черновик без полного чеклиста
        // финиш не проходит, а startSpecNodeCoding этот результат
        // намеренно игнорирует — кодинг-цепочка важче замка мастера.
        #expect(wizard.errorMessage == nil
                || (wizard.errorMessage ?? "").hasPrefix("Finish the specification"))
    }

    @Test("startSpecNodeCoding: узел не runnable — сессия удалена, nil")
    func startCodingNotRunnable() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        state.addWorkspace(path: root.path)
        // Статус done — canStartCoding false → startCoding возвращает nil.
        let (db, node, _) = try seedSpecNode(root: root.path, status: "done")
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        let chat = state.startSpecNodeCoding(wizard: wizard, node: node)
        #expect(chat == nil)
        #expect(wizard.errorMessage == "Only the next runnable task can start")
        // Созданная под кодинг сессия удалена из БД и памяти.
        #expect(state.sessions.allSatisfy { !$0.title.contains("TASK-1") })
        #expect(state.pendingSpecNodePrompt == nil)
    }

    @Test("openSpecNodeChat: связь есть, чата нет нигде — materialize nil")
    func openNodeChatGhostLink() throws {
        let state = makeState()
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let (db, node, _) = try seedSpecNode(root: root.path)
        let projectID = ProjectIdentityLogic.projectID(for: root.path)
        // Связь на несуществующий чат (не в sessions, не в project DB,
        // не в standalone): все три источника пусты → честный nil.
        try db.makeSpecStore().linkNodeSession(ProjectSpecNodeSession(
            id: UUID().uuidString, projectID: projectID, nodeID: node.id,
            sessionID: "ghost-session", state: "active",
            createdAt: Int64(Date().timeIntervalSince1970),
            updatedAt: Int64(Date().timeIntervalSince1970)))
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        let chat = state.openSpecNodeChat(wizard: wizard, nodeID: node.id)
        #expect(chat == nil)
        #expect(wizard.errorMessage == "Coding chat not found")
    }

    @Test("openSpecNodeChat: happy — чат подобран из БД проекта")
    func openNodeChatFromDatabase() throws {
        let root = try tempProjectRoot()
        defer { try? FileManager.default.removeItem(atPath: root.path) }
        let (db, node, _) = try seedSpecNode(root: root.path)
        let wizard = SpecWizardSession(
            projectPath: root.path, projectName: "P", database: db,
            providerID: nil, routeProvider: { _, _ in nil })

        // Первый прогон: старт кодинга в состоянии А (создаёт+связывает чат).
        let stateA = makeState()
        stateA.addWorkspace(path: root.path)
        let chat = try #require(stateA.startSpecNodeCoding(wizard: wizard, node: node))
        _ = chat

        // Новое состояние (пустая память): чат из связи берётся из БД.
        let stateB = makeState()
        let reopened = try #require(stateB.openSpecNodeChat(wizard: wizard, nodeID: node.id))
        #expect(reopened.id == chat.id, "тот же чат подобран из project DB")
        #expect(stateB.selectedSession?.id == chat.id)
        #expect(stateB.dismissedSpecWizardPaths.contains(root.path))
    }
}