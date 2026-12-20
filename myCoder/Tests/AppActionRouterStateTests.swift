import AppKit
import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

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
    func makeState(_ label: String = #function) -> AppState {
        AppState(defaults: TestDefaults("action-state-\(label)"))
    }

    /// Временной каталог проекта: путь существует, поэтому `wizardSession`
    /// не отклоняет его как «folder not found».
    func makeTempProject(_ label: String = #function) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-wizard-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Очистка БД wizard-сессии: пул подключений и каталог (кэш сессий живёт в своём `AppState`).
    func cleanup(projectPath: String, directory: URL?) {
        ProjectDatabaseManager.evictProject(projectPath: projectPath)
        if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Богатый AppState: проект, сессия, серверный/кастомный/веб-провайдеры.
    func richState(_ label: String = #function) -> AppState {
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
        // Fresh defaults migrate to the selected point-context mode, but with
        // no internal model assigned (asserted below) the effective pipeline
        // flags stay off: point context does not run without its model.
        #expect(state.contextMode == .pointContext)
        #expect(context?["isPointContextEnabled"] as? Bool == false)
        #expect(context?["isLocalQueryPlannerEnabled"] as? Bool == false)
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
        // Only srv + empty + custom are supported chat providers.
        #expect(providers?.count == 3)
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
        #expect(webConnected == nil)
        let webOffline = providers?.first { ($0["id"] as? String) == "web:web2" }
        #expect(webOffline == nil)
    }

    @Test("Direct stays active in preparation until the first authorized POST, even after a cooldown")
    func directGenerationAwaitsDispatch() {
        let state = makeState()
        let center = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: "a", assistantID: "response", awaitingDispatch: true)
        #expect(center.isActive(turn))
        #expect(center.phase(for: "a") == .preparing)
        let until = Date().addingTimeInterval(120)
        center.receive(.retryWaiting(attempt: nil, until: until), for: turn)
        #expect(center.phase(for: "a") == .retrying(attempt: nil, at: until))
        center.receive(.requestStarted, for: turn)
        #expect(center.phase(for: "a") == .requesting)
        #expect(state.endGeneration(turn))
    }

    @Test("Rejected Direct dispatch never enters requesting and ignores a stale start")
    func directGenerationDeniedBeforeDispatch() {
        let state = makeState()
        let center = state.environment.turnPhases
        let turn = state.beginGeneration(sessionID: "a", awaitingDispatch: true)
        #expect(center.phase(for: "a") == .preparing)
        #expect(state.endGeneration(turn, phase: .failed(reason: "disabled")))
        #expect(!center.receive(.requestStarted, for: turn))
        #expect(center.phase(for: "a") == .failed(reason: "disabled"))
        let other = state.beginGeneration(sessionID: "b")
        #expect(center.phase(for: "b") == .requesting)
        #expect(state.endGeneration(other))
    }

    @Test("snapshot: streaming/loading-состояние и регистр-зависимые ключи")
    func snapshotStreamingFlags() {
        let state = makeState()
        state.beginGeneration(sessionID: "a")
        state.beginGeneration(sessionID: "b")
        state.isLoading = true
        state.selectedSession = ChatSession(id: "s9", title: "Selected")
        state.loadingChatSessionID = "s9"
        let snapshot = AppActionRouter.shared.snapshot(appState: state)

        let app = snapshot["app"] as? [String: Any]
        #expect(app?["isStreaming"] as? Bool == true)
        #expect(app?["isLoading"] as? Bool == true)
        #expect(app?["streamingSessionIds"] as? [String] == ["a", "b"])

        let ui = snapshot["ui"] as? [String: Any]
        #expect(ui?["isLoadingMessages"] as? Bool == true)
    }

    @Test("app.state: история загружается только для выбранного чата")
    func snapshotSelectedChatHistoryLoading() async throws {
        let state = makeState()
        let a = ChatSession(id: "history-a", title: "First")
        let b = ChatSession(id: "history-b", title: "Second")
        state.sessions = [a, b]

        func localSnapshot() async throws -> [String: Any] {
            try await AppActionRouter.shared.perform(action: "app.state", params: [:], appState: state, source: .local)
        }
        func loadingFlag() async throws -> Bool? {
            let snapshot = try await localSnapshot()
            let ui = try #require(snapshot["ui"] as? [String: Any])
            return ui["isLoadingMessages"] as? Bool
        }

        state.selectedSession = a
        #expect(try await loadingFlag() == false)
        state.loadingChatSessionID = a.id
        #expect(try await loadingFlag() == true)

        // Selection already changed; SwiftUI has not cleared the old load yet.
        state.selectedSession = b
        #expect(try await loadingFlag() == false)
        state.selectedSession = nil
        #expect(try await loadingFlag() == false)

        state.selectedSession = b
        state.loadingChatSessionID = b.id
        #expect(try await loadingFlag() == true)
        state.loadingChatSessionID = nil
        #expect(try await loadingFlag() == false)

        let idle = try await localSnapshot()
        // A load-only ID must not appear as an additional field in the response.
        state.loadingChatSessionID = "detached-history-load"
        let detached = try await localSnapshot()
        let idleJSON = try JSONSerialization.data(withJSONObject: idle, options: .sortedKeys)
        let detachedJSON = try JSONSerialization.data(withJSONObject: detached, options: .sortedKeys)
        #expect(detachedJSON == idleJSON)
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
        let session = try state.uiServices.specWizard.session(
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
        let session = try state.uiServices.specWizard.session(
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
}
