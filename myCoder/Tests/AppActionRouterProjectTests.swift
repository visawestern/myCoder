import AppKit
import Foundation
import Testing
@testable import myCoder
import MyCoderStorageTestSupport
import MyCoderTestSupport

/// Покрытие веток `AppActionRouter`, не затронутых базовым пакетом:
/// создание/открытие/выбор проекта, снапшот с открытым проектом (счётчик
/// индексируемых файлов), wizard-состояние с настоящей декомпозицией (узлы,
/// ревизии, связки) и тильда-пути.
///
/// Входы: временные каталоги на диске и изолированный тестовый дом
/// UserDefaults; wizard-сессии и БД создаются в изолированной тестовой базе.
/// Выходы: проверенные ответы роутера и состояние, применённое к AppState.
@MainActor
@Suite("AppActionRouter — проекты, wizard-цепочки, индексы", .serialized)
struct AppActionRouterProjectTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("action-project"))
    }

    private func makeTempDir(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-proj-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func cleanup(projectPath: String, directories: [URL]) {
        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        for dir in directories {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    /// Единая проверка ошибки действия: do/catch вместо `#expect(throws:)`,
    /// который не типизирует async-броски в swift-testing.
    private func expectAppError(
        _ text: String,
        perform: () async throws -> [String: Any]
    ) async {
        do {
            _ = try await perform()
            Issue.record("unexpected success")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains(text))
        } catch {
            Issue.record("wrong error type")
        }
    }

    // MARK: - project.create

    @Test("project.create: каталог существует")
    func createExistingDirectory() async throws {
        let state = makeState()
        let project = try makeTempDir("create-existing")

        let result = try await AppActionRouter.shared.perform(
            action: "project.create",
            params: ["path": project.path, "name": "Notes"],
            appState: state)
        #expect(result["status"] as? String == "created")
        #expect(result["name"] as? String == "Notes")
        #expect(result["path"] as? String == ChatSession.normalizedPath(project.path))
        #expect(result["mode"] as? String == ProjectCreationMode.empty.rawValue)
        #expect(result["workspaceId"] as? String == state.selectedWorkspace?.id)

        let opened = state.workspaces.first {
            ChatSession.normalizedPath($0.path) == ChatSession.normalizedPath(project.path)
        }
        // The immediate selection and the shared catalog must agree before
        // and after a second window reloads the project by its directory.
        let id = try #require(opened?.id)
        #expect(opened?.name == "Notes" && state.selectedWorkspace?.name == "Notes")
        let sibling = makeState()
        await sibling.loadProjectsFromDatabase()
        #expect(sibling.workspaces.first { $0.id == id }?.name == "Notes")
        let reopened = try #require(sibling.addWorkspace(path: project.path))
        #expect(reopened.name == "Notes" && reopened.id == id)
        #expect(state.databaseBridge.loadProjects().first { $0.id == id }?.name == "Notes")
        await state.loadProjectsFromDatabase()
        #expect(state.workspaces.first { $0.id == id }?.name == "Notes")
        cleanup(projectPath: project.path, directories: [project])
    }

    @Test("project.create: каталога нет — отказ; createDirectory создаёт")
    func createMissingAndGeneratedDirectory() async throws {
        let state = makeState()

        await expectAppError("Not found: folder") {
            try await AppActionRouter.shared.perform(
                action: "project.create",
                params: ["path": "/nonexistent-mycoder-dir", "name": "Nope"],
                appState: state)
        }

        let generated = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-proj-gen-\(UUID().uuidString)", isDirectory: true)
        let result = try await AppActionRouter.shared.perform(
            action: "project.create",
            params: ["path": generated.path, "createDirectory": true],
            appState: state)
        #expect(result["name"] as? String == generated.lastPathComponent)
        #expect(FileManager.default.fileExists(atPath: generated.path))
        // Пустое имя параметра не перекрывает имя из пути.
        let fallback = try await AppActionRouter.shared.perform(
            action: "project.create",
            params: ["path": generated.path, "name": ""],
            appState: state)
        #expect(fallback["name"] as? String == generated.lastPathComponent)
        cleanup(projectPath: generated.path, directories: [generated])
    }

    @Test("project.create: режим wizard открывает сессию")
    func createInWizardMode() async throws {
        let state = makeState()
        let project = try makeTempDir("create-wizard")

        let result = try await AppActionRouter.shared.perform(
            action: "project.create",
            params: ["path": project.path, "mode": "wizard"],
            appState: state)
        #expect(result["mode"] as? String == ProjectCreationMode.wizard.rawValue)
        #expect(result["wizard"] is [String: Any])
        #expect(state.activeSpecWizardProjectPath == ChatSession.normalizedPath(project.path))
        cleanup(projectPath: project.path, directories: [project])
    }

    @Test("project.create: нет параметра path — ошибка")
    func createMissingPath() async throws {
        let state = makeState()
        await expectAppError("Missing parameter: path") {
            try await AppActionRouter.shared.perform(
                action: "project.create", params: [:], appState: state)
        }
    }

    // MARK: - project.open

    @Test("project.open: существующий каталог, существующий workspace")
    func openExistingAndKnownWorkspace() async throws {
        let state = makeState()
        let project = try makeTempDir("open")

        let created = try await AppActionRouter.shared.perform(
            action: "project.open",
            params: ["path": project.path, "name": "Named"],
            appState: state)
        #expect(created["status"] as? String == "opened")
        #expect(workspaceID(created) != nil)
        #expect(workspacePath(created) == ChatSession.normalizedPath(project.path))

        // Повторное открытие того же пути выбирает существующий workspace
        // и возвращает тот же идентификатор.
        let reopened = try await AppActionRouter.shared.perform(
            action: "project.open",
            params: ["path": project.path],
            appState: state)
        #expect(workspaceID(reopened) == workspaceID(created))

        let dir = try makeTempDir("open-new")
        let added = try await AppActionRouter.shared.perform(
            action: "project.open",
            params: ["path": dir.path],
            appState: state)
        #expect(added["status"] as? String == "opened")
        #expect(workspaceID(added) != workspaceID(created))
        cleanup(projectPath: dir.path, directories: [project, dir])
    }

    /// Идентификатор workspace из ответа роутера.
    private func workspaceID(_ result: [String: Any]) -> String? {
        (result["workspace"] as? [String: Any])?["id"] as? String
    }

    private func workspacePath(_ result: [String: Any]) -> String? {
        (result["workspace"] as? [String: Any])?["path"] as? String
    }

    @Test("project.open: отсутствующий каталог и createDirectory")
    func openMissingAndGenerated() async throws {
        let state = makeState()
        await expectAppError("Not found: folder") {
            try await AppActionRouter.shared.perform(
                action: "project.open",
                params: ["path": "/nonexistent-mycoder-open"],
                appState: state)
        }

        let generated = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-open-gen-\(UUID().uuidString)", isDirectory: true)
        let result = try await AppActionRouter.shared.perform(
            action: "project.open",
            params: ["path": generated.path, "createDirectory": true],
            appState: state)
        #expect(result["status"] as? String == "opened")
        #expect(FileManager.default.fileExists(atPath: generated.path))
        cleanup(projectPath: generated.path, directories: [generated])
    }

    // MARK: - project.select

    @Test("project.select: по id и по пути")
    func selectByIdAndPath() async throws {
        let state = makeState()
        let project = try makeTempDir("select")

        _ = try await AppActionRouter.shared.perform(
            action: "project.open", params: ["path": project.path], appState: state)
        let workspace = state.workspaces.first(where: {
            ChatSession.normalizedPath($0.path) == ChatSession.normalizedPath(project.path)
        })

        let byID = try await AppActionRouter.shared.perform(
            action: "project.select", params: ["id": workspace?.id ?? ""], appState: state)
        #expect(byID["status"] as? String == "selected")
        #expect(state.selectedWorkspace?.id == workspace?.id)

        let byPath = try await AppActionRouter.shared.perform(
            action: "project.select", params: ["path": project.path], appState: state)
        #expect(byPath["status"] as? String == "selected")

        cleanup(projectPath: project.path, directories: [project])
    }

    @Test("project.select: неизвестный путь и отсутствие параметров")
    func selectErrors() async throws {
        let state = makeState()

        await expectAppError("Not found: workspace") {
            try await AppActionRouter.shared.perform(
                action: "project.select", params: ["path": "/nope-mycoder"], appState: state)
        }

        await expectAppError("Missing parameter: id or path") {
            try await AppActionRouter.shared.perform(
                action: "project.select", params: [:], appState: state)
        }
    }

    // MARK: - snapshot с открытым проектом

    @Test("snapshot: открытый проект считается через индекс файлов")
    func snapshotWithOpenProject() async throws {
        let state = makeState()
        let project = try makeTempDir("snapshot-open")
        defer { cleanup(projectPath: project.path, directories: [project]) }

        _ = try await AppActionRouter.shared.perform(
            action: "project.open", params: ["path": project.path], appState: state)
        #expect(state.selectedWorkspace != nil)

        let snapshot = AppActionRouter.shared.snapshot(appState: state)
        #expect(snapshot["selectedWorkspaceId"] as? String == state.selectedWorkspace?.id)

        let context = snapshot["context"] as? [String: Any]
        #expect(context?["indexedFileCount"] as? Int == 0)

        let projectsState = AppActionRouter.shared.projectState(appState: state)
        #expect(projectsState["workspace"] is [String: Any])
        #expect(projectsState["selectedSessionId"] is NSNull)

        // Тильда в пути резолвится, но каталога не существует.
        await expectAppError("Not found: folder") {
            try await AppActionRouter.shared.perform(
                action: "wizard.state",
                params: ["path": "~/definitely-missing-mycoder"],
                appState: state)
        }
    }

    // MARK: - wizard с декомпозицией

    @Test("wizard.spec.edit + декомпозиция: узлы, ревизии, next-runnable")
    func wizardWithDecomposition() async throws {
        try #require(TestRunDetector.isRunningTests)
        let scratch = try makeTempDir("wizard-decomp")
        let project = scratch.appendingPathComponent("project", isDirectory: true)
        let home = scratch.appendingPathComponent("db-home", isDirectory: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home)
            try? FileManager.default.removeItem(at: scratch)
        }
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        let defaults = TestDefaults("wizard-decomp-owner")
        defer { defaults.removeDomain() }
        let database = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        let state = AppState(defaults: defaults, databaseBridge: database)
        try #require(state.databaseBridge === database && database.db.isInMemory)
        let owner = try database.openProjectDatabase(for: project.path)
        let file = owner.databaseFileURL.resolvingSymlinksInPath()
        try #require(file.path.hasPrefix(home.resolvingSymlinksInPath().path + "/"),
                     "Wizard storage must belong to the injected scratch home")
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        let session = try state.uiServices.specWizard.session(
            projectPath: project.path, projectName: "Notes", appState: state)
        session.draft.goal = "Offline notes app"
        session.draft.stack = "SwiftUI"
        #expect(session.saveDraft())

        // Редактирование спеки создаёт первую ревизию (saveSpecificationEdits).
        _ = try await AppActionRouter.shared.perform(
            action: "wizard.spec.edit",
            params: ["markdown": "# Spec\n\nOffline notes."],
            appState: state)
        guard let revision = session.latestRevision else {
            Issue.record("spec edit did not create a revision")
            return
        }

        // Настоящая декомпозиция в БД проекта: два узла и одно ребро.
        let projectID = ProjectIdentityLogic.projectID(for: session.projectPath)
        // Node dependencies must be seeded in the same store used by the wizard.
        let store = session.store
        let first = ProjectSpecNode(
            id: "n1", projectID: projectID, revisionID: revision.id,
            externalKey: "T1", title: "First", description: "Do first",
            kind: "task", status: "pending", sortOrder: 1,
            acceptanceCriteriaJSON: #"[{"title":"works"}]"#,
            createdAt: 1, updatedAt: 1
        )
        let second = ProjectSpecNode(
            id: "n2", projectID: projectID, revisionID: revision.id,
            externalKey: "T2", title: "Second", description: "Then do second",
            kind: "task", status: "pending", sortOrder: 2,
            acceptanceCriteriaJSON: nil, createdAt: 1, updatedAt: 1
        )
        try store.insertDecomposition(nodes: [first, second], edges: [
            ProjectSpecEdge(id: "e1", projectID: projectID, fromNodeID: first.id,
                            toNodeID: second.id, kind: "depends_on", createdAt: 1)
        ])
        session.nodes = try store.nodes(revisionID: revision.id)

        // Снапшот wizard: ревизии, узлы, зависимости, следующий узел.
        let wizard = AppActionRouter.shared.wizardState(session: session, appState: state)
        #expect(wizard["specification"] as? String == "# Spec\n\nOffline notes.")
        let latestRevision = wizard["latestRevision"] as? [String: Any]
        #expect(latestRevision?["version"] as? Int64 == revision.version)
        #expect(latestRevision?["source"] as? String == "user")
        #expect(latestRevision?["parentRevisionId"] is NSNull)

        let revisionRows = wizard["revisions"] as? [[String: Any]]
        #expect(revisionRows?.count == 1)

        let nodeRows = wizard["nodes"] as? [[String: Any]]
        #expect(nodeRows?.count == 2)
        let firstRow = nodeRows?.first { ($0["key"] as? String) == "T1" }
        #expect(firstRow?["title"] as? String == "First")
        #expect(firstRow?["status"] as? String == "pending")
        #expect(firstRow?["order"] as? Int64 == 1)
        #expect(firstRow?["acceptanceCriteria"] is [[String: Any]])
        // Ребро n1→n2 читается как «n1 зависит от n2»
        // (`dependencies(of:)` идёт по toNodeID).
        #expect(firstRow?["dependsOn"] as? [String] == ["T2"])
        #expect(firstRow?["sessionIds"] as? [String] == [])
        #expect(firstRow?["revisionId"] as? String == revision.id)

        let secondRow = nodeRows?.first { ($0["key"] as? String) == "T2" }
        #expect(secondRow?["dependsOn"] as? [String] == [])
        #expect(secondRow?["acceptanceCriteria"] is NSNull)

        // У T1 есть незавершённая зависимость, поэтому первым runnable идёт T2.
        let next = wizard["nextRunnableNode"] as? [String: Any]
        #expect(next?["key"] as? String == "T2")

        // wizard.node.next через роутер возвращает тот же узел, что и снапшот.
        let nextAction = try await AppActionRouter.shared.perform(
            action: "wizard.node.next", params: [:], appState: state)
        #expect((nextAction["node"] as? [String: Any])?["key"] as? String == "T2")

        // wizard.node.status по ключу: выполненный узел перестаёт быть next.
        let status = try await AppActionRouter.shared.perform(
            action: "wizard.node.status",
            params: ["key": "T1", "status": "done"],
            appState: state)
        #expect((status["nodes"] as? [[String: Any]])?.count == 2)
        #expect(session.nodes.first(where: { $0.externalKey == "T1" })?.status == "done")

        let nextAfter = try await AppActionRouter.shared.perform(
            action: "wizard.node.next", params: [:], appState: state)
        #expect((nextAfter["node"] as? [String: Any])?["key"] as? String == "T2")

        // Неизвестный статус — ошибка роутера.
        await expectAppError("Unknown node status") {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.status",
                params: ["key": "T2", "status": "unknown"],
                appState: state)
        }

        // wizard.node.linkSession: сессия привязывается к узлу.
        _ = try await AppActionRouter.shared.perform(
            action: "wizard.node.linkSession",
            params: ["nodeId": "n1", "sessionId": "chat-1"],
            appState: state)
        #expect(session.nodeSessions(for: "n1").map(\.sessionID) == ["chat-1"])

        let linked = AppActionRouter.shared.wizardState(session: session, appState: state)
        let linkedRows = linked["nodes"] as? [[String: Any]]
        let linkedFirst = linkedRows?.first { ($0["key"] as? String) == "T1" }
        #expect(linkedFirst?["sessionIds"] as? [String] == ["chat-1"])
    }

    @Test("wizard.spec.edit: пустая спека отклоняется")
    func wizardSpecEditEmpty() async throws {
        let state = makeState()
        let project = try makeTempDir("wizard-empty-spec")
        defer { cleanup(projectPath: project.path, directories: [project]) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        let session = try state.uiServices.specWizard.session(
            projectPath: project.path, projectName: "Notes", appState: state)
        session.saveSpecificationEdits("   ")
        await expectAppError("The specification cannot be empty") {
            try await AppActionRouter.shared.perform(
                action: "wizard.spec.edit", params: ["markdown": "   "], appState: state)
        }
    }

    @Test("goalRow: прямой вызов проекции с планом")
    func goalRowWithPlan() {
        var goal = UserGoal(title: "Ship notes app")
        goal.plan = [
            UserGoal.PlanItem(title: "Draft spec", status: .todo, note: nil),
            UserGoal.PlanItem(title: "Write code", status: .todo, note: nil)
        ]
        goal.plan[0].status = .done

        let row = AppActionRouter.shared.goalRow(goal)
        #expect(row["id"] as? String == goal.id.uuidString)
        #expect(row["title"] as? String == "Ship notes app")
        #expect(row["state"] as? String == goal.state.rawValue)
        #expect(row["planCount"] as? Int == 2)
        #expect(row["doneCount"] as? Int == 1)
        #expect(row["createdAt"] is TimeInterval)
        #expect(row["updatedAt"] is TimeInterval)

        let plan = row["plan"] as? [[String: Any]]
        #expect(plan?.count == 2)
        #expect(plan?.first?["title"] as? String == "Draft spec")
        #expect(plan?.first?["status"] as? String == UserGoal.PlanItem.Status.done.rawValue)
    }

    @Test("questionRow: прямой вызов проекции")
    func questionRowDirect() {
        let question = SpecInterviewQuestion(
            id: "q1", question: "Which database?",
            suggestedAnswers: ["SQLite", "None"], done: false, summary: nil)
        let row = AppActionRouter.shared.questionRow(question)
        #expect(row["id"] as? String == "q1")
        #expect(row["question"] as? String == "Which database?")
        #expect(row["suggestedAnswers"] as? [String] == ["SQLite", "None"])
        #expect(row["done"] as? Bool == false)
        #expect(row["summary"] is NSNull)

        let summarized = SpecInterviewQuestion(
            id: "q2", question: "Scope?", suggestedAnswers: [], done: true, summary: "MVP only")
        let row2 = AppActionRouter.shared.questionRow(summarized)
        #expect(row2["summary"] as? String == "MVP only")
        #expect(row2["done"] as? Bool == true)
    }
}
