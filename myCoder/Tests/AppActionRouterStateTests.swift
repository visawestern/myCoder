import AppKit
import Foundation
import Testing
@testable import myCoder

/// Покрытие снапшотов состояния `AppActionRouter` (`app.state`, `project.state`,
/// `wizard.state`) и безопасных действий маршрутизатора, которые не ходят в
/// сеть и не запускают процессы.
///
/// Входы: реальный `AppState` в изолированном UserDefaults-домене (в тестовом
/// режиме — временный home, без сети/clean-slate) и временный проект для
/// wizard-сессии.
/// Выходы: проверенные словари снапшотов, применённые мутации состояния и
/// зафиксированные ошибки параметров.
/// Зависимости: SpecWizardSessionStore/ProjectDatabaseManager пишут в
/// изолированную тестовую БД (см. `ProjectDatabaseManager.currentDatabaseURL`).
@MainActor
@Suite("AppActionRouter — снапшоты состояния и безопасные действия", .serialized)
struct AppActionRouterStateTests {

    // MARK: - helpers

    /// AppState в собственном домене UserDefaults, чтобы значение одного
    /// теста не протекало в другой.
    private func makeState(_ label: String = #function) -> AppState {
        AppState(defaults: UserDefaults(suiteName: "action-state-\(label)-\(UUID().uuidString)")!)
    }

    /// Временной каталог проекта: путь существует, поэтому `wizardSession`
    /// не отклоняет его как «folder not found».
    private func makeTempProject(_ label: String = #function) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-wizard-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Полная очистка wizard-сессии и её БД: кэш, пул подключений, каталог.
    private func cleanup(projectPath: String, directory: URL?) {
        SpecWizardSessionStore.shared.evict(projectPath: projectPath)
        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Богатый AppState: проект, сессия, серверный/кастомный/веб-провайдеры.
    private func richState(_ label: String = #function) -> AppState {
        let state = makeState(#function)
        state.serverProviders = [
            MimoProviderResponse(id: "srv", name: "MiMo Serve", models: [
                "b-model": MimoProviderModel(id: "b-model"),
                "a-model": MimoProviderModel(id: "a-model")
            ]),
            MimoProviderResponse(id: "empty", name: "Empty", models: [:])
        ]
        state.customProviders = [
            CustomProvider(id: "custom", name: "Custom", type: .openAI,
                           baseURL: "https://api.example.com", isEnabled: true, models: ["m1", "m0"])
        ]
        state.providerConnectivity = ["srv": true, "custom": false]
        WebProviderStore.save([
            WebProviderConfig(id: "web1", vendor: .kimi, loginConfirmedAt: Date()),
            WebProviderConfig(id: "web2", vendor: .qwen)
        ], defaults: state.defaults)
        state.workspaces = [Workspace(id: "ws1", name: "Project", path: "/tmp", branch: "main")]
        state.sessions = [ChatSession(id: "s1", title: "Chat", directory: "/tmp")]
        state.selectedSession = state.sessions.first
        state.showSettings = true
        state.settingsTab = .storage
        state.showTerminal = true
        return state
    }

    // MARK: - snapshot

    @Test("snapshot: пустое состояние — все блоки и NSNull-поля")
    func snapshotEmpty() {
        let state = makeState()
        let snapshot = AppActionRouter.shared.snapshot(appState: state)

        let app = snapshot["app"] as? [String: Any]
        #expect(app?["language"] as? String == state.appLanguage.rawValue)
        #expect(app?["isStreaming"] as? Bool == false)
        #expect(app?["streamingSessionIds"] as? [String] == [])

        let selection = snapshot["selection"] as? [String: Any]
        #expect(selection?["providerId"] as? String == "")
        #expect(selection?["agentMode"] as? String == AgentMode.build.rawValue)

        let ui = snapshot["ui"] as? [String: Any]
        #expect(ui?["sidebarVisible"] as? Bool == true)
        #expect(ui?["showTerminal"] as? Bool == false)
        #expect(ui?["settingsTab"] as? String == SettingsTab.general.rawValue)
        #expect(ui?["isLoadingMessages"] as? Bool == false)

        #expect(snapshot["activeSpecWizardProjectPath"] is NSNull)
        #expect((snapshot["workspaces"] as? [[String: Any]])?.isEmpty == true)
        #expect((snapshot["sessions"] as? [[String: Any]])?.isEmpty == true)
        #expect(snapshot["selectedSessionId"] is NSNull)
        #expect(snapshot["selectedWorkspaceId"] is NSNull)
        #expect((snapshot["providers"] as? [[String: Any]])?.isEmpty == true)

        let context = snapshot["context"] as? [String: Any]
        #expect(context?["isPointContextEnabled"] as? Bool == true)
        #expect(context?["isLocalQueryPlannerEnabled"] as? Bool == true)
        #expect(context?["isCompiling"] as? Bool == false)
        #expect(context?["stage"] as? String == "")
        #expect(context?["indexedFileCount"] as? Int == 0)
        let internalModels = context?["internalModels"] as? [[String: Any]]
        #expect(internalModels?.isEmpty == true)
        #expect(context?["assemblyRunning"] as? Bool == false)
        let assemblyLog = context?["assemblyLog"] as? [[String: Any]]
        #expect(assemblyLog?.isEmpty == true)

        let switchBlock = snapshot["modelSwitchCompaction"] as? [String: Any]
        #expect(switchBlock?["active"] as? Bool == false)
    }

    @Test("snapshot: богатое состояние — проекты, сессии, провайдеры, UI")
    func snapshotRich() {
        let state = richState()
        let snapshot = AppActionRouter.shared.snapshot(appState: state)

        let app = snapshot["app"] as? [String: Any]
        #expect(app?["version"] is String)

        let ui = snapshot["ui"] as? [String: Any]
        #expect(ui?["showSettings"] as? Bool == true)
        #expect(ui?["showTerminal"] as? Bool == true)
        #expect(ui?["settingsTab"] as? String == SettingsTab.storage.rawValue)

        let workspaces = snapshot["workspaces"] as? [[String: Any]]
        #expect(workspaces?.count == 1)
        #expect(workspaces?.first?["branch"] as? String == "main")

        let sessions = snapshot["sessions"] as? [[String: Any]]
        #expect(sessions?.first?["id"] as? String == "s1")
        #expect(sessions?.first?["updatedAt"] is TimeInterval)

        #expect(snapshot["selectedSessionId"] as? String == "s1")
        #expect(snapshot["selectedWorkspaceId"] is NSNull)

        let providers = snapshot["providers"] as? [[String: Any]]
        // srv + empty + custom + web1 + web2 = 5 строк
        #expect(providers?.count == 5)
        let server = providers?.first { ($0["id"] as? String) == "srv" }
        let serverModels = server?["models"] as? [String]
        #expect(serverModels == ["a-model", "b-model"])
        #expect(server?["isConnected"] as? Bool == true)
        let empty = providers?.first { ($0["id"] as? String) == "empty" }
        let emptyModels = empty?["models"] as? [String]
        #expect(emptyModels?.isEmpty == true)
        #expect(empty?["isConnected"] as? Bool == false)
        let custom = providers?.first { ($0["id"] as? String) == "custom" }
        let customModels = custom?["models"] as? [String]
        #expect(customModels == ["m1", "m0"])
        #expect(custom?["isConnected"] as? Bool == true)
        let webConnected = providers?.first { ($0["id"] as? String) == "web:web1" }
        #expect(webConnected?["isConnected"] as? Bool == true)
        #expect(webConnected?["models"] is [String])
        let webOffline = providers?.first { ($0["id"] as? String) == "web:web2" }
        #expect(webOffline?["isConnected"] as? Bool == false)
    }

    @Test("snapshot: streaming/loading-состояние и регистр-зависимые ключи")
    func snapshotStreamingFlags() {
        let state = makeState()
        state.isStreaming = true
        state.streamingSessionIDs = ["b", "a"]
        state.isLoading = true
        state.loadingChatSessionID = "s9"
        let snapshot = AppActionRouter.shared.snapshot(appState: state)

        let app = snapshot["app"] as? [String: Any]
        #expect(app?["isStreaming"] as? Bool == true)
        #expect(app?["isLoading"] as? Bool == true)
        #expect(app?["streamingSessionIds"] as? [String] == ["a", "b"])

        let ui = snapshot["ui"] as? [String: Any]
        #expect(ui?["isLoadingMessages"] as? Bool == true)
    }

    // MARK: - projectState

    @Test("projectState: без выбранного проекта")
    func projectStateWithoutWorkspace() {
        let state = makeState()
        state.sessions = [ChatSession(id: "s1", title: "Chat")]
        let result = AppActionRouter.shared.projectState(appState: state)

        #expect(result["workspace"] is NSNull)
        let rows = result["sessions"] as? [[String: Any]]
        #expect(rows?.count == 1)
        // Без проекта роутер возвращает только проект+сессии: ключа
        // selectedSessionId в раннем выходе нет вовсе.
        #expect(result["selectedSessionId"] == nil)
    }

    @Test("projectState: с выбранным проектом")
    func projectStateWithWorkspace() {
        let state = makeState()
        let workspace = Workspace(id: "ws1", name: "Project", path: "/tmp", branch: "dev")
        state.selectedWorkspace = workspace
        state.selectedSession = ChatSession(id: "s1", title: "Chat", directory: "/tmp")

        let result = AppActionRouter.shared.projectState(appState: state)
        #expect(result["workspace"] as? [String: Any]? != nil)
        #expect(result["selectedSessionId"] as? String == "s1")
    }

    // MARK: - wizardState

    @Test("wizardState: сессия временного проекта")
    func wizardStateFreshSession() throws {
        let state = makeState()
        let project = try makeTempProject("wizard-state")
        let session = try SpecWizardSessionStore.shared.session(
            projectPath: project.path,
            projectName: "Notes",
            appState: state
        )
        defer { cleanup(projectPath: project.path, directory: project) }

        #expect(session.projectPath == ChatSession.normalizedPath(project.path))
        let wizard = AppActionRouter.shared.wizardState(session: session, appState: state)

        #expect(wizard["projectPath"] as? String == session.projectPath)
        #expect(wizard["projectName"] as? String == "Notes")
        #expect(wizard["active"] as? Bool == false)
        #expect(wizard["canFinish"] as? Bool == false)

        let draft = wizard["draft"] as? [String: Any]
        #expect(draft?["status"] as? String == SpecWizardDraft.Status.draft.rawValue)
        #expect(draft?["step"] as? String == SpecWizardStep.setup.rawValue)
        #expect(draft?["visibleStep"] as? String == SpecWizardStep.setup.rawValue)
        #expect(draft?["goal"] as? String == "")
        #expect(draft?["updatedAt"] is TimeInterval)

        let checklist = wizard["checklist"] as? [[String: Any]]
        #expect(checklist?.count == SpecWizardChecklistLogic.ItemID.allCases.count)
        #expect(checklist?.allSatisfy { ($0["done"] as? Bool) == false } == true)
        #expect(checklist?.first?["state"] as? String == "pending")

        let turns = wizard["turns"] as? [[String: Any]]
        #expect(turns?.isEmpty == true)
        #expect(wizard["currentQuestion"] is NSNull)
        #expect(wizard["completedSummary"] is NSNull)
        #expect(wizard["specification"] as? String == "")
        #expect(wizard["latestRevision"] is NSNull)
        let nodes = wizard["nodes"] as? [[String: Any]]
        #expect(nodes?.isEmpty == true)
        let revisions = wizard["revisions"] as? [[String: Any]]
        #expect(revisions?.isEmpty == true)
        #expect(wizard["nextRunnableNode"] is NSNull)
        #expect(wizard["isLoading"] as? Bool == false)
        #expect(wizard["error"] is NSNull)
    }

    @Test("wizardState: заполненный черновик и активный проект")
    func wizardStateFilledDraft() throws {
        let state = makeState()
        let project = try makeTempProject("wizard-filled")
        let session = try SpecWizardSessionStore.shared.session(
            projectPath: project.path,
            projectName: "Notes",
            appState: state
        )
        defer { cleanup(projectPath: project.path, directory: project) }

        session.draft.goal = "Offline notes app"
        session.draft.stack = "SwiftUI"
        session.draft.constraints = "No network"
        session.draft.plannerModel = "free"
        session.draft.coderModel = "free"
        #expect(session.saveDraft())

        state.activeSpecWizardProjectPath = session.projectPath
        let wizard = AppActionRouter.shared.wizardState(session: session, appState: state)

        // `step` — данные, `visibleStep` — сохранённая позиция: в init зафиксирована
        // на .setup и не перескакивает сама при появлении краткого брифа.
        #expect(wizard["active"] as? Bool == true)
        let draft = wizard["draft"] as? [String: Any]
        #expect(draft?["goal"] as? String == "Offline notes app")
        #expect(draft?["stack"] as? String == "SwiftUI")
        #expect(draft?["plannerModel"] as? String == "free")
        #expect(draft?["step"] as? String == SpecWizardStep.interview.rawValue)
        #expect(draft?["visibleStep"] as? String == SpecWizardStep.setup.rawValue)

        let checklist = wizard["checklist"] as? [[String: Any]]
        let briefItem = checklist?.first { ($0["key"] as? String) == "brief" }
        #expect(briefItem?["done"] as? Bool == true)
        #expect(briefItem?["state"] as? String == "done")
    }

    // MARK: - perform: app.*

    @Test("Безопасные действия app.*: настройки, переключатели, язык")
    func appActions() async throws {
        let state = makeState()

        // `app.language.set` меняет язык рантайма целиком — другие suites
        // (QuotaGate) сверяют локализованные сообщения. Возвращаем исходный.
        let original = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = original }

        let open = try await AppActionRouter.shared.perform(
            action: "app.settings.open", params: ["tab": "Storage"], appState: state)
        #expect(open["status"] as? String == "open")
        #expect(open["tab"] as? String == SettingsTab.storage.rawValue)
        #expect(state.showSettings)
        #expect(state.settingsTab == .storage)

        let unknownTab = try await AppActionRouter.shared.perform(
            action: "app.settings.open", params: ["tab": "Nope"], appState: state)
        #expect(unknownTab["tab"] as? String == SettingsTab.storage.rawValue)

        let close = try await AppActionRouter.shared.perform(
            action: "app.settings.close", params: [:], appState: state)
        #expect(close["status"] as? String == "closed")
        #expect(!state.showSettings)

        // Значения по умолчанию разные (sidebarVisible=true, showTerminal=false),
        // поэтому сверяемся с фактическим предыдущим состоянием, а не с true.
        for (action, keyPath) in [("app.sidebar.toggle", \AppState.sidebarVisible),
                                 ("app.terminal.toggle", \AppState.showTerminal),
                                 ("app.goal.toggle", \AppState.showGoal),
                                 ("app.search.toggle", \AppState.showSearch),
                                 ("app.notifications.toggle", \AppState.showNotifications)] {
            let before = state[keyPath: keyPath]
            let first = try await AppActionRouter.shared.perform(
                action: action, params: [:], appState: state)
            #expect(first["visible"] as? Bool == !before)
            #expect(state[keyPath: keyPath] == !before)

            let second = try await AppActionRouter.shared.perform(
                action: action, params: ["visible": false], appState: state)
            #expect(second["visible"] as? Bool == false)
            #expect(!state[keyPath: keyPath])

            let third = try await AppActionRouter.shared.perform(
                action: action, params: ["visible": true], appState: state)
            #expect(third["visible"] as? Bool == true)
            #expect(state[keyPath: keyPath])
        }

        let language = try await AppActionRouter.shared.perform(
            action: "app.language.set", params: ["language": "ru"], appState: state)
        #expect(language["language"] as? String == AppLanguage.russian.rawValue)
        #expect(state.appLanguage == .russian)

        let mode = try await AppActionRouter.shared.perform(
            action: "app.agentMode.set", params: ["mode": "Plan"], appState: state)
        #expect(mode["mode"] as? String == AgentMode.plan.rawValue)
        #expect(state.agentMode == .plan)

        let level = try await AppActionRouter.shared.perform(
            action: "app.accessLevel.set", params: ["level": "Full access"], appState: state)
        #expect(level["level"] as? String == AccessLevel.fullAccess.rawValue)
        #expect(state.accessLevel == .fullAccess)

        let variant = try await AppActionRouter.shared.perform(
            action: "app.variant.set", params: ["variant": "low"], appState: state)
        #expect(variant["variant"] as? String == "low")
        #expect(state.selectedVariant == "low")
    }

    @Test("Безопасные действия app.flag.set: три имени и неизвестное")
    func appFlagSet() async throws {
        let state = makeState()
        for (name, keyPath) in [("maxTokens", \AppState.maxTokens),
                                ("askBeforeChanges", \AppState.askBeforeChanges),
                                ("inputDropdownEnabled", \AppState.inputDropdownEnabled)] {
            let result = try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": name, "value": true], appState: state)
            #expect(result["name"] as? String == name)
            #expect(result["value"] as? Bool == true)
            #expect(state[keyPath: keyPath])

            let off = try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": name, "value": false], appState: state)
            #expect(off["value"] as? Bool == false)
            #expect(!state[keyPath: keyPath])
        }

        do {
            try await AppActionRouter.shared.perform(
                action: "app.flag.set", params: ["name": "nope", "value": true], appState: state)
            Issue.record("unexpected success for app.flag.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter name: nope"))
        } catch {
            Issue.record("wrong error type for app.flag.set")
        }
    }

    // MARK: - perform: списки

    @Test("Безопасные действия списков: project/session/provider/model/goal")
    func listingActions() async throws {
        let state = richState()

        let projects = try await AppActionRouter.shared.perform(
            action: "project.list", params: [:], appState: state)
        let projectRows = projects["workspaces"] as? [[String: Any]]
        #expect(projectRows?.count == 1)

        let projectsState = try await AppActionRouter.shared.perform(
            action: "project.state", params: [:], appState: state)
        #expect(projectsState["workspace"] is NSNull)

        let sessions = try await AppActionRouter.shared.perform(
            action: "session.list", params: [:], appState: state)
        let sessionRows = sessions["sessions"] as? [[String: Any]]
        #expect(sessionRows?.count == 1)
        #expect(sessions["selectedSessionId"] as? String == "s1")

        let providers = try await AppActionRouter.shared.perform(
            action: "provider.list", params: [:], appState: state)
        let providerRows = providers["providers"] as? [[String: Any]]
        #expect(providerRows?.count == 5)

        let models = try await AppActionRouter.shared.perform(
            action: "model.list", params: [:], appState: state)
        #expect(models["models"] as? [String] is [String])
        #expect(models["selectedModel"] is String)

        let selectedProvider = try await AppActionRouter.shared.perform(
            action: "provider.select", params: ["id": "custom"], appState: state)
        #expect(selectedProvider["providerId"] as? String == "custom")
        #expect(state.selectedProviderID == "custom")

        let selectedModel = try await AppActionRouter.shared.perform(
            action: "model.select", params: ["id": "m0"], appState: state)
        #expect(selectedModel["modelId"] as? String == "m0")
        #expect(state.selectedModel == "m0")

        let goalState = try await AppActionRouter.shared.perform(
            action: "goal.state", params: [:], appState: state)
        #expect(goalState["goals"] is [[String: Any]])
        #expect(goalState["activeGoalId"] != nil)

        let goalList = try await AppActionRouter.shared.perform(
            action: "goal.list", params: [:], appState: state)
        #expect(goalList["goals"] is [[String: Any]])

        // Мост accessibility требует инициализированного NSApplication:
        // `activate()` разыменовывает NSApp (fatal error при nil).
        _ = NSApplication.shared
        let uiTree = try await AppActionRouter.shared.perform(
            action: "ui.tree", params: [:], appState: state)
        #expect(uiTree["trusted"] as? Bool == true)
        #expect(uiTree["nodes"] is [[String: Any]])
    }

    @Test("Безопасные действия wizard.*: сохранение, спека, узлы, финиш")
    func wizardActions() async throws {
        let state = makeState()
        let project = try makeTempProject("wizard-actions")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        let saved = try await AppActionRouter.shared.perform(
            action: "wizard.save",
            params: ["goal": "Offline notes", "stack": "SwiftUI",
                     "constraints": "No network", "plannerModel": "free", "coderModel": "free"],
            appState: state)
        let draft = saved["draft"] as? [String: Any]
        #expect(draft?["goal"] as? String == "Offline notes")
        #expect(draft?["step"] as? String == SpecWizardStep.interview.rawValue)

        let spec = try await AppActionRouter.shared.perform(
            action: "wizard.spec.edit",
            params: ["markdown": "# Spec\n\nOffline notes."],
            appState: state)
        #expect(spec["specification"] as? String == "# Spec\n\nOffline notes.")
        let specDraft = spec["draft"] as? [String: Any]
        #expect(specDraft?["specVersion"] as? Int == 1)

        let next = try await AppActionRouter.shared.perform(
            action: "wizard.node.next", params: [:], appState: state)
        #expect(next["node"] is NSNull)
        #expect(next["reason"] as? String == "No runnable node")

        let finished = try await AppActionRouter.shared.perform(
            action: "wizard.finish", params: ["forced": true], appState: state)
        #expect(finished["projectPath"] as? String == ChatSession.normalizedPath(project.path))
        #expect(state.activeSpecWizardProjectPath == nil)
    }

    // MARK: - perform: ошибки параметров

    @Test("Ошибочные параметры: невалидные значения и отсутствующие")
    func invalidParameters() async throws {
        let state = makeState()

        do {
            try await AppActionRouter.shared.perform(
                action: "app.language.set", params: ["language": "klingon"], appState: state)
            Issue.record("unexpected success for app.language.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter language: klingon"))
        } catch {
            Issue.record("wrong error type for app.language.set")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "app.language.set", params: [:], appState: state)
            Issue.record("unexpected success for app.language.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: language"))
        } catch {
            Issue.record("wrong error type for app.language.set")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "app.agentMode.set", params: ["mode": "Fly"], appState: state)
            Issue.record("unexpected success for app.agentMode.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter mode: Fly"))
        } catch {
            Issue.record("wrong error type for app.agentMode.set")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "app.accessLevel.set", params: ["level": "Root"], appState: state)
            Issue.record("unexpected success for app.accessLevel.set")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Invalid parameter level: Root"))
        } catch {
            Issue.record("wrong error type for app.accessLevel.set")
        }

        do {
            try await AppActionRouter.shared.perform(
                action: "session.select", params: ["id": "missing"], appState: state)
            Issue.record("unexpected success for session.select")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: session missing"))
        } catch {
            Issue.record("wrong error type for session.select")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "session.export", params: ["id": "missing"], appState: state)
            Issue.record("unexpected success for session.export")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: session transcript missing"))
        } catch {
            Issue.record("wrong error type for session.export")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.state", params: [:], appState: state)
            Issue.record("unexpected success for wizard.state")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: path"))
        } catch {
            Issue.record("wrong error type for wizard.state")
        }
        // wizard-действия проверяют параметры только после резолва сессии,
        // поэтому сюда нужен существующий проект.
        let project = try makeTempProject("wizard-params")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.answer", params: [:], appState: state)
            Issue.record("unexpected success for wizard.answer")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: answer"))
        } catch {
            Issue.record("wrong error type for wizard.answer")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.spec.edit", params: [:], appState: state)
            Issue.record("unexpected success for wizard.spec.edit")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: markdown"))
        } catch {
            Issue.record("wrong error type for wizard.spec.edit")
        }
        // Узел резолвится до чтения `status`, поэтому пустые параметры дают notFound.
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.status", params: [:], appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.status", params: ["nodeId": "n1", "status": "wrong"], appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        // Мост accessibility требует инициализированного NSApplication.
        _ = NSApplication.shared
        do {
            try await AppActionRouter.shared.perform(
                action: "ui.setValue", params: [:], appState: state)
            Issue.record("unexpected success for ui.setValue")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Missing parameter: value"))
        } catch {
            Issue.record("wrong error type for ui.setValue")
        }
    }

    @Test("Ошибочные параметры wizard.*: путь/узлы не найдены")
    func wizardNotFoundErrors() async throws {
        let state = makeState()

        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.state", params: ["path": "/nope"], appState: state)
            Issue.record("unexpected success for wizard.state")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: folder /nope"))
        } catch {
            Issue.record("wrong error type for wizard.state")
        }

        let project = try makeTempProject("wizard-missing-node")
        defer { cleanup(projectPath: project.path, directory: project) }
        state.workspaces = [Workspace(id: "ws1", name: "Notes", path: project.path)]
        state.activeSpecWizardProjectPath = project.path

        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.status",
                params: ["nodeId": "n1", "status": "done"],
                appState: state)
            Issue.record("unexpected success for wizard.node.status")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.status")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.start", params: ["nodeId": "n1"], appState: state)
            Issue.record("unexpected success for wizard.node.start")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.start")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.node.linkSession",
                params: ["nodeId": "n1", "sessionId": "s1"],
                appState: state)
            Issue.record("unexpected success for wizard.node.linkSession")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Not found: node"))
        } catch {
            Issue.record("wrong error type for wizard.node.linkSession")
        }
        do {
            try await AppActionRouter.shared.perform(
                action: "wizard.interview.start", params: [:], appState: state)
            Issue.record("unexpected success for wizard.interview.start")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains("Save the project brief and model roles first"))
        } catch {
            Issue.record("wrong error type for wizard.interview.start")
        }
    }
}