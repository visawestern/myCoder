import AppKit
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Рендер-покрытие корневых вью с реальными данными: выбранный чат, шаги плана,
/// субагенты, изменения git, записи реестра проектов. Условные ветки вью
/// (`if let`, `ForEach`, пустые состояния) исполняются на настоящих моделях.
@MainActor
@Suite("View smoke: богатое состояние")
struct RichStateSmokeTests {

    /// Репозиторий самого проекта — настоящий git-репозиторий, поэтому
    /// GitPanelView читает реальные изменения, а не заглушку.
    private var repoRoot: String { #filePath
        .replacingOccurrences(of: "/myCoder/Tests/RichStateSmokeTests.swift", with: "")
    }

    private func richState(_ label: String) -> AppState {
        let state = ViewSmokeHarness.makeState(label)
        let ws = Workspace(id: "ws1", name: "myCoder", path: repoRoot, branch: "main")
        let chat = ChatSession(
            id: "chat1", title: "Покрытие тестами",
            messages: [
                Message(id: "m1", role: .user, content: "Сделай покрытие",
                        isFinished: true),
                Message(id: "m2", role: .assistant, content: "Работаю",
                        isStreaming: true, isFinished: false),
            ],
            isActive: true, directory: repoRoot, branch: "main",
            sessionGoal: "Покрыть 95% функций", modelID: "m1", providerID: "p1")
        state.workspaces = [ws]
        state.selectedWorkspace = ws
        state.sessions = [chat]
        state.selectedSession = chat
        state.sidebarProjectSessions = [ws.id: [chat]]
        state.sidebarProjectlessSessions = [
            ChatSession(id: "chat2", title: "Отдельный чат", directory: ""),
        ]
        state.pinnedSidebarItemIDs = [SidebarPinID.chat("chat2"),
                                      SidebarPinID.project(ws.id)]
        state.gitRepositoryPath = repoRoot
        state.gitBranch = "main"
        state.gitBranches = ["main", "feature"]
        state.vcsChanges = [
            MimoVcsFileDiff(path: "Sources/A.swift", status: "M",
                            additions: 10, deletions: 2),
            MimoVcsFileDiff(path: "Sources/B.swift", status: "A",
                            additions: 30, deletions: 0),
        ]
        state.sessionGitTotals = SessionGitTotals(additions: 40, deletions: 2)
        state.stepsBySessionID = ["chat1": [
            TaskStep(title: "Собрать", status: .completed),
            TaskStep(title: "Написать", status: .inProgress),
            TaskStep(title: "Прогнать", status: .waiting),
        ]]
        state.subagentSessions = [
            ChatSession(id: "sub1", title: "Субагент 1", parentSessionID: "chat1",
                        subagentStatus: "running"),
            ChatSession(id: "sub2", title: "Субагент 2", parentSessionID: "chat1",
                        subagentStatus: "done"),
        ]
        state.subagentParentSession = chat
        state.projectRegistryEntries = [
            ProjectRegistryEntry(path: repoRoot, name: "myCoder",
                                 lastOpenedAt: Date(), defaultProviderID: "p1",
                                 defaultModelID: "m1", archivedAt: nil),
        ]
        state.projects = [Project(id: "pr1", name: "myCoder", path: repoRoot,
                                  description: "Проект покрытия")]
        state.modelRoutingConfiguration = ModelRoutingConfiguration()
        state.serverProviders = [
            MimoProviderResponse(id: "p1", name: "Provider 1",
                                 models: ["m1": MimoProviderModel(id: "m1",
                                                                 name: "Model 1")]),
        ]
        state.customProviders = [
            CustomProvider(id: "c1", name: "Custom", type: .openAI,
                           baseURL: "https://api.example.com/v1", apiKey: "k",
                           isEnabled: true, models: ["m1"], acpEnabled: false),
        ]
        state.selectedProviderID = "p1"
        state.selectedModel = "m1"
        state.showGoal = true
        state.showTerminal = true
        return state
    }

    @Test("ContentView: выбранный чат с сообщениями, терминалом и целью")
    func contentViewRich() {
        let state = richState("rich-content")
        ViewSmokeHarness.render(ContentView(), state: state,
                                sizes: [CGSize(width: 1400, height: 900)],
                                schemes: [.dark, .light])
    }

    @Test("ContentView: стриминг и компиляция контекста в выбранном чате")
    func contentViewStreamingRich() {
        let state = richState("rich-content-streaming")
        state.beginGeneration(sessionID: "chat1")
        state.contextCompilingSessionIDs = ["chat1"]
        state.contextPreparationStages = ["chat1": "чтение файлов"]
        state.loadingChatSessionID = "chat1"
        state.modelSwitchCompactionNotice = ModelSwitchCompactionNotice(
            previousModel: "big", newModel: "small",
            usedTokens: 90_000, limitTokens: 32_000, phase: .pending,
            alternatives: [], summaryMessageID: nil, noticeMessageID: nil,
            error: nil)
        ViewSmokeHarness.render(ContentView(), state: state,
                                sizes: [CGSize(width: 1400, height: 900)],
                                schemes: [.dark])
    }

    @Test("TopBarView: с целью чата, ветками и моделью")
    func topBarRich() {
        let state = richState("rich-topbar")
        ViewSmokeHarness.render(TopBarView(), state: state,
                                sizes: [CGSize(width: 1200, height: 64)])
    }

    @Test("GitPanelView: реальные изменения репозитория")
    func gitPanelRich() {
        let state = richState("rich-git")
        ViewSmokeHarness.render(GitPanelView(), state: state,
                                sizes: [CGSize(width: 1000, height: 600)])
    }

    @Test("SidebarView: проекты, закреплённые чаты, отдельный чат")
    func sidebarRich() {
        let state = richState("rich-sidebar")
        ViewSmokeHarness.render(SidebarView(), state: state,
                                sizes: [CGSize(width: 300, height: 900)])
    }

    @Test("RightPanelView: шаги плана, субагенты, терминал, git")
    func rightPanelRich() {
        let state = richState("rich-right-panel")
        ViewSmokeHarness.render(RightPanelView(), state: state,
                                sizes: [CGSize(width: 360, height: 950)])
    }

    @Test("SettingsView: реестр проектов и провайдеры с моделями")
    func settingsRich() {
        let state = richState("rich-settings")
        for tab in [SettingsTab.storage, .providers, .modelSettings, .usage] {
            state.settingsTab = tab
            ViewSmokeHarness.render(SettingsView(), state: state,
                                    sizes: [CGSize(width: 1200, height: 850)],
                                    schemes: [.dark])
        }
    }

    @Test("BottomPanelView: терминал и git-вкладка")
    func bottomPanelRich() {
        let state = richState("rich-bottom")
        ViewSmokeHarness.render(BottomPanelView(), state: state,
                                sizes: [CGSize(width: 1000, height: 300)])
    }

    @Test("ChatPanelView напрямую: выбранный чат")
    func chatPanelRich() {
        let state = richState("rich-chat-panel")
        ViewSmokeHarness.render(ChatPanelView(databaseBridge: state.databaseBridge), state: state,
                                sizes: [CGSize(width: 1000, height: 800)])
    }
}
