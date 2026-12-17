import SwiftUI
import Foundation
import AppKit

/// Состояние приложения: выбранный проект, чаты, провайдеры
/// и всё, за чем наблюдает интерфейс.
///
/// Хранимые свойства живут здесь, поведение разнесено по
/// соседним файлам-расширениям.
///
/// Класс целиком изолирован на главном акторе: всё состояние интерфейса
/// читается и пишется только с главного потока, поэтому ни одно правило
/// интерфейса не может увидеть наполовину обновлённое состояние.
@MainActor
package class AppState: ObservableObject {
    package let instanceID = UUID().uuidString.prefix(8)
    deinit {
        let observers = [subagentObserver, providersObserver, modelMetadataObserver, browserSessionObserver]
        for observer in observers.compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        MyCoderAPIServer.appendLog("💀 AppState.deinit: id=\(instanceID)")
    }
    /// The UserDefaults instance used for persistence.  Public so tests can
    /// inject a dedicated instance (e.g. `UserDefaults(suiteName:)`) instead
    /// of racing on the shared `.standard` domain.
    package var defaults: UserDefaults = .standard

    /// Шов открытия папки в Finder именно этого инстанса (не глобал):
    /// тесты ставят рекордер на своём `AppState` и не трогают чужие швы.
    /// Production-дефолт идёт через единый шов `ChatFileOpenLogic`.
    package var folderOpener: (URL) -> Void = { ChatFileOpenLogic.openFolder($0) }

    @Published package var selectedProject: Project?
    @Published package var selectedTask: TaskItem?
    @Published package var projects: [Project] = []
    @Published package var sessions: [ChatSession] = []
    @Published package var selectedSession: ChatSession? {
        didSet {
            // Любая смена чата убирает визард, открытый над другим чатом.
            if oldValue?.id != selectedSession?.id { hideSpecWizardIfHostLeft() }
            // Режим контекста — на каждый чат: применяем сохранённый режим сессии.
            applyContextModeForSelectedSession()
        }
    }
    @Published package var showTerminal = false
    @Published package var showGoal = false { didSet { defaults.set(showGoal, forKey: "com.mycoder.showGoal"); if showGoal, consoleVisible { consoleVisible = false } } }
    /// Monotonic counter; incremented to move keyboard focus into the message input.
    @Published package var inputFocusRequest = 0
    @Published package var consoleVisible = false { didSet { if consoleVisible, sidebarVisible { sidebarVisible = false }; if consoleVisible, showGoal { showGoal = false } } }
    /// Кнопка «все инструменты на этот ход» (книга, п. 2.3): без сужения классификатором.
    @Published package var forceAllToolsForTurn = false
    /// Enable the in-input command palette dropdown (plan Раздел 6 Блок 3 п.30); saved across launches (M11).
    @Published package var inputDropdownEnabled = true { didSet { defaults.set(inputDropdownEnabled, forKey: "com.mycoder.inputDropdownEnabled") } }
    @Published package var showSearch = false
    @Published package var showProjectCreation = false
    /// Distinguishes the two entries in the sidebar's New Project dropdown:
    /// gated until the project specification is finished or force-finished).
    @Published package var projectCreationMode: ProjectCreationMode = .empty
    /// Project whose spec wizard is currently blocking the chat area.
    @Published package var activeSpecWizardProjectPath: String?
    /// Чат, поверх которого открыт визард (nil — стартовый экран проекта).
    @Published package var specWizardHostSessionID: String?
    /// Незаконченные визарды: путь проекта → id его чата (пометка на вкладке).
    @Published package var unfinishedWizardChats: [String: String] = [:]
    /// Paths the user explicitly left this session. Restarting the app forgets
    /// this, so an unfinished draft still gates chat after a relaunch.
    package var dismissedSpecWizardPaths: Set<String> = []
    /// Coder prompt that must be sent once the selected chat is loaded.
    @Published package var pendingSpecNodePrompt: PendingSpecNodePrompt?
    @Published package var isStreaming = false
    @Published package var isLoading = false
    /// Sessions with a live model turn (streaming or waiting for a plan
    /// question). The sidebar shows an activity indicator on those rows, so a
    /// turn that keeps running in the background stays visible while the user
    /// reads another chat.
    @Published package var streamingSessionIDs: Set<String> = []
    /// Session whose chat history load is currently in flight. The composer
    /// shows the loading line while this is non-nil (mirrors
    /// `MessageStore.loadingSessionID`).
    @Published package var loadingChatSessionID: String?
    /// Sessions with a context-assembly run in flight (C1). The composer line
    /// and the send guard read the SELECTED session's entry only, so a run in
    /// one chat never paints or blocks another chat.
    @Published package var contextCompilingSessionIDs: Set<String> = []
    /// Current stage line per session (C1).
    @Published package var contextPreparationStages: [String: String] = [:]
    /// Complete context-assembly journal per session (C1). The composer status
    /// line is a spoiler over the selected chat's journal.
    @Published package var contextAssemblyLogs: [String: ContextAssemblyLogLogic.Log] = [:]
    /// Compaction that follows a model switch into a smaller context window.
    /// The chat compacts before it continues; the user can stop the
    /// compaction, roll it back, or pick a model with a larger window
    /// (user directive 2026-11-08).
    @Published package var modelSwitchCompactionNotice: ModelSwitchCompactionNotice?
    /// Режим контекста текущего чата (директива 2026-12-05): обычный/точечный/
    /// оркестратор; прежние переключатели — проекции (см. AppState+ContextMode).
    @Published package var contextMode: ContextMode = .normal {
        didSet {
            guard !applyingContextModeFromSession else { return } // применение из сессии не персистится
            defaults.set(contextMode.rawValue, forKey: ContextMode.storageKey)
            persistContextModeToSelectedSession()
        }
    }

    package var applyingContextModeFromSession = false

    /// Режим, который реально применяется к ходу. Без назначенной внутренней
    /// модели точечный и оркестратор не работают (собирать контекст некому),
    /// поэтому ход идёт как обычный, а UI требует назначить модель.
    package var effectiveContextMode: ContextMode {
        ContextModeLogic.effectiveMode(
            selected: contextMode,
            hasInternalModel: !InternalModelStore.shared.models.isEmpty)
    }

    /// Сбор точечного контекста перед отправкой. Чтение — из эффективного
    /// режима; запись оставлена для старых вызовов/тестов и переводится в
    /// режим (`false` → обычный, `true` → точечный).
    package var isPointContextEnabled: Bool {
        get { ContextModeLogic.collectsPointContext(effectiveContextMode) }
        set {
            if !newValue {
                contextMode = .normal
            } else if contextMode == .normal {
                contextMode = .pointContext
            }
        }
    }

    /// Внутренняя модель планирует запрос. Больше не отдельный переключатель:
    /// точечный режим и оркестратор включают её сами.
    package var isLocalQueryPlannerEnabled: Bool {
        get { ContextModeLogic.usesInternalPlanner(effectiveContextMode) }
        set {
            if !newValue {
                contextMode = .normal
            } else if contextMode == .normal {
                contextMode = .pointContext
            }
        }
    }

    /// Разбор «адвоката дьявола» после каждого ответа — только оркестратор.
    package var runsDevilsAdvocate: Bool {
        ContextModeLogic.runsDevilsAdvocate(effectiveContextMode)
    }

    @Published package var selectedModel = ""
    @Published package var selectedProviderID = ""
    @Published package var providerConnectivity: [String: Bool] = [:]
    @Published package var maxTokens = true
    @Published package var askBeforeChanges = true
    @Published package var sidebarVisible = true { didSet { if sidebarVisible, consoleVisible { consoleVisible = false } } }
    
    @Published package var serverConnected = false
    @Published package var serverHost = "127.0.0.1"
    @Published package var serverPort = 4096
    @Published package var serverProviders: [MimoProviderResponse] = []
    @Published package var customProviders: [CustomProvider] = []
    /// Per-provider result of the last model refresh. Exposed in Settings so a
    /// bad URL, authentication failure, or unsupported response is actionable
    /// instead of looking like a mysterious empty model list.
    @Published package var providerModelLoadMessages: [String: String] = [:]
    /// Bumped whenever a local/web provider config or custom-provider list is
    /// saved. Provider options are computed from disk-backed stores, so without
    /// this SwiftUI would not re-render the chat model menu after a Settings
    /// refresh (plan Раздел 1 п.3).
    @Published package var providerCatalogRevision = 0
    /// Bumped whenever a manual model-metadata override changes. The context
    /// badge reads `ModelMetadataStore` directly, so SwiftUI needs a published
    /// signal to recalculate the window right after a Settings edit (C6).
    @Published package private(set) var modelMetadataRevision = 0

    /// M1 model router: active routing configuration for the current
    /// project/chat. Loaded from `ModelRoutingStore` whenever the project or
    /// the open chat changes; assignments survive switching back to single
    /// mode (they are kept as an inactive configuration).
    @Published package var modelRoutingConfiguration = ModelRoutingConfiguration()
    /// Whether the routing editor edits a chat override (true) or the project
    /// default (false).
    @Published package var modelRoutingScopeIsChat = false
    /// Actually executed route nodes of the open chat — the panel only ever
    /// shows real runs, never promised ones. Mutated only through the routing
    /// APIs in `AppState+Routing.swift` (the setter must stay reachable from
    /// that extension file, so it is internal, not private(set)).
    @Published package var modelRouteJournal: [TurnRouteJournalEntry] = []
    /// Bumped on every routing save so the composer label re-renders.
    @Published package var modelRoutingRevision = 0

    @Published package var workspaces: [Workspace] = []
    /// Lightweight registry snapshot used to reconcile sidebar visibility with
    /// Storage archive actions without hiding an unknown legacy workspace.
    @Published package var projectRegistryEntries: [ProjectRegistryEntry] = []
    package var isNavigatingHistory = false
    /// Pending message from local API. ChatPanelView observes this to trigger sends.
    @Published package var apiPendingMessage: String?
    
    /// Guards navigationHistory/navigationIndex mutations. The `selectedWorkspace`
    /// didSet can fire from any thread (tests, background init tasks), so the
    /// truncate+append must be atomic or removeSubrange races into an
    /// out-of-range fatal error (Round 10 crash, still reproduced under parallel
    /// test runs — now fixed with a real lock, not just a bounds check).
    package let navigationLock = NSLock()
    
    @Published package var selectedWorkspace: Workspace? {
        didSet {
            if ProjectFileIndexWatcherLifecycleLogic.shouldRestart(
                oldProjectPath: oldValue?.path,
                newProjectPath: selectedWorkspace?.path
            ) {
                updateProjectFileIndexWatcher(for: selectedWorkspace)
            }
            guard let workspace = selectedWorkspace else { return }

            // E04 (Раздел 8 п.48): open-time integrity check — a corrupted
            // per-project DB must surface an offer to restore the latest
            // backup instead of silently crashing or serving stale data.
            // Only on a real project switch: the workspace is reassigned on
            // every click and git refresh, and each check read the whole
            // database (audit 2026-12-11, F37).
            let path = workspace.path
            if oldValue?.path != path {
                Task.detached(priority: .utility) {
                    if case .corrupt(let message) = ProjectOpenIntegrity.checkOnOpen(projectPath: path) {
                        let alert = ProjectIntegrityAlert(projectPath: path, message: message)
                        await MainActor.run { self.projectIntegrityAlert = alert }
                    }
                }
            }

            navigationLock.lock()
            guard !isNavigatingHistory else {
                navigationLock.unlock()
                return
            }
            if navigationHistory.isEmpty || navigationHistory.last?.id != workspace.id {
                // Atomically recompute the safe truncation point under the lock:
                // both the bounds check AND the mutation now happen on the same
                // thread, so a concurrent didSet can't interleave.
                if navigationIndex >= 0 && navigationIndex < navigationHistory.count {
                    let cutoff = navigationIndex + 1
                    if cutoff < navigationHistory.count {
                        navigationHistory.removeSubrange(cutoff..<navigationHistory.count)
                    } else {
                        navigationHistory = [navigationHistory[navigationIndex]]
                    }
                }
                navigationHistory.append(workspace)
                navigationIndex = navigationHistory.count - 1
            }
            navigationLock.unlock()
        }
    }
    @Published package var navigationHistory: [Workspace] = []
    @Published package var navigationIndex: Int = -1
    @Published package var settings = AppSettings.load() {
        didSet {
            settings.save()
            ModelProxyRotation.shared.update(text: settings.httpProxy)
            // «Index repositories for instant grep» переключает реальный
            // FSEvents-watcher: выключение останавливает индексацию, включение
            // запускает её для текущего проекта.
            if oldValue.indexRepositories != settings.indexRepositories || oldValue.indexNewFolders != settings.indexNewFolders {
                updateProjectFileIndexWatcher(for: selectedWorkspace)
            }
        }
    }
    @Published package var accessLevel: AccessLevel = .askBeforeChanges {
        didSet {
            guard !isSyncingAccessLevel else { return }
            defaults.set(accessLevel.rawValue, forKey: "com.mycoder.accessLevel")
            Task { await applyAccessLevelToServer() }
        }
    }
    @Published package var selectedVariant: String = "high" {
        didSet {
            defaults.set(selectedVariant, forKey: "com.mycoder.selectedVariant")
        }
    }
    @Published package var agentMode: AgentMode = .build {
        didSet {
            defaults.set(agentMode.rawValue, forKey: "com.mycoder.agentMode")
        }
    }
    @Published package var showSettings = false
    @Published package var showRemoteConnection = false
    /// Панель защищённого соединения myCoder ↔ myCoder.
    @Published package var showMyCoderRemote = false
    /// Открытые вкладки проектов (тонкая полоса над чатом).
    @Published package var openProjectTabIDs: [String] = []
    /// Недавние проекты в порядке использования.
    @Published package var recentProjectTabIDs: [String] = []
    /// Открытые вкладки ЧАТОВ в строке заголовка окна (порядок слева направо).
    @Published package var openChatTabs: [ChatTab] = []
    /// Стек недавно закрытых вкладок для меню «Вернуть закрытую вкладку»
    /// (не больше ChatTabStripLogic.maxRecentlyClosed записей).
    @Published package var recentlyClosedChatTabs: [ChatTab] = []
    @Published package var settingsTab: SettingsTab = .general
    /// Execution steps per chat (C2). The header badge and the right panel
    /// read the SELECTED chat's steps, so a plan from chat A never appears in
    /// chat B.
    @Published package var stepsBySessionID: [String: [TaskStep]] = [:]
    @Published package var pendingQuestionRequest: PendingQuestionRequest?
    @Published package var vcsChanges: [MimoVcsFileDiff] = []
    @Published package var sessionGitTotals = SessionGitTotals(additions: 0, deletions: 0)
    /// Sub-agent chats of the selected session, shown in the right panel
    /// between the GitHub tools and the plan. Clicking a row navigates into
    /// the child chat transcript.
    @Published package var subagentSessions: [ChatSession] = []
    /// Parent chat when the selected session is a sub-agent. The right panel
    /// keeps a back breadcrumb and lists the child's siblings instead of
    /// emptying itself after navigation.
    @Published package var subagentParentSession: ChatSession?
    @Published package var gitBranch = "main"
    @Published package var gitBranches: [String] = []
    @Published package var gitStatusMessage: String?
    /// Set by slash commands (`/commit`, `/pr`, `/review`) to open the
    /// corresponding git dialog (E08, Раздел 5 п.13/15/16). ContentView
    /// presents one `.sheet(item:)` that switches on this value.
    @Published package var pendingGitAction: GitUIAction?
    /// Set when a project is opened and its database fails the open-time
    /// integrity check (E04, Раздел 8 п.48). ContentView offers to restore
    /// the latest auto-backup.
    @Published package var projectIntegrityAlert: ProjectIntegrityAlert?
    @Published package var gitRepositoryPath: String?
    /// DI-швы для headless-тестов: подменяют реальные git-процессы.
    /// Дефолт nil — прод-поведение `GitRepository.commitAll/push`.
    package var gitCommitRunner: (@Sendable (String, String) async throws -> GitOperationResult)?
    package var gitPushRunner: (@Sendable (String) async throws -> GitOperationResult)?
    @Published package var workspaceSortOrder: WorkspaceSortOrder = .recentUse
    @Published package var workspaceViewMode: WorkspaceViewMode = .list
    @Published package var workspaceFilterQuery: String = ""
    @Published package var workspaceFilterPreset: WorkspaceFilterPreset = .all
    @Published package var showWorkspaceSearchField = false
    @Published package var workspacesSectionExpanded = true
    /// Chats of every project, keyed by project id. Loaded per project so the
    /// sidebar can show every project's children instead of only the selected
    /// project's (F71).
    @Published package var sidebarProjectSessions: [String: [ChatSession]] = [:]
    /// Sub-agent chats of every loaded sidebar chat, keyed by the parent chat id.
    @Published package var sidebarChildrenByParentID: [String: [ChatSession]] = [:]
    /// Parent chats whose sub-agent list is expanded in the sidebar.
    @Published package var expandedSidebarChatIDs: Set<String> = []
    /// Chats that belong to no project. Each one becomes its own top-level
    /// sidebar row (F71).
    @Published package var sidebarProjectlessSessions: [ChatSession] = []
    /// Sidebar rows pinned to the top (project ids and project-less chat ids).
    @Published package var pinnedSidebarItemIDs: Set<String> = []
    /// Quick archive popover from the sidebar (plan Раздел 11 Блок 2 п.16).
    @Published package var showArchivePopover = false
    @Published package var showNotifications = false
    @Published package var showWorkspacesOverview = false
    @Published package var showBranchPicker = false
    @Published package var showRemoveProviderConfirmation = false
    @Published package var pendingProviderToDelete: CustomProvider?
    @Published package var notificationService = NotificationService()
    /// One-shot "show this message" request raised by a notification tap.
    /// ChatPanelView consumes it after the target chat's history is loaded.
    @Published package var messageFocusRequest: MessageFocusRequest?
    @Published package var transientProviderNotification: AppNotification? = nil
    /// Short-lived feedback for shell actions such as Cmd+Option+Z.
    @Published package var shellActionNotice: String?
    @Published package var shellActionNoticeTone: UndoActionFeedbackTone = .success
    private var providersObserver: NSObjectProtocol? = nil
    private var subagentObserver: NSObjectProtocol? = nil
    private var modelMetadataObserver: NSObjectProtocol? = nil
    /// Kept so `deinit` can remove it (audit 2026-12-11, F58).
    private var browserSessionObserver: NSObjectProtocol? = nil
    /// Режим выбора темы: вручную или «Авто» (owner directive 2026-12-07).
    /// В «Авто» приложение само переключает Sci-Fi Light (10:00–18:00) и
    /// Dark (остальное время) и перепроверяет каждую минуту.
    @Published package var appThemeMode: AppThemeMode = .manual {
        didSet {
            defaults.set(appThemeMode.rawValue, forKey: "com.mycoder.themeMode")
            refreshAutoThemeTimer()
        }
    }

    /// Минутный таймер авто-темы; живёт в AppState+AutoTheme.
    package var autoThemeTask: Task<Void, Never>?

    @Published package var appTheme: AppTheme = .dark {
        didSet {
            defaults.set(appTheme.rawValue, forKey: "com.mycoder.theme")
            Color.mimo.setTheme(appTheme)
            // Cached markdown carries resolved NSColors. Drop it on a theme
            // switch so no row can reuse the previous palette (white text on
            // a white bubble after Dark → Light).
            MarkdownAttributedStringBuilder.clearCaches()
            // То же для подсветки кода: старые записи с прежней палитрой
            // больше недостижимы, их нужно освободить.
            CodeSyntaxHighlighter.resetHighlightCache()
        }
    }
    
    package var mimoClient: MimoServeClient
    package var isSyncingAccessLevel = false
    package let gitRefreshCoalescer = GitRefreshCoalescer()
    /// Число идущих git-операций; меняется только begin/endGitBusy.
    @Published package var gitBusyCount = 0
    
    // Database integration. Production defaults to the shared bridge; tests
    // and embedders can provide isolated storage per AppState instance.
    package let databaseBridge: DatabaseBridge

    /// Audit 2026-09-13 (user DB pollution): the XCTest check missed
    /// swift-testing runs entirely — `swift test` does NOT link XCTest into
    /// the runner process, so the old detector returned false in CI/local
    /// `swift test`. The shared `TestRunDetector` now also probes the
    /// swift-testing runtime classes.
    private static let isRunningTests: Bool = TestRunDetector.isRunningTests

    /// Sandbox root for auxiliary per-person files (audit log, legacy
    /// registry import) when running tests. Project state itself lives in the
    /// database, which is in-memory under the test runner.
    package let registryHomeDirectory: URL

    // MiMo Serve connection manager (now optional)
    @Published package var serverConnectionManager: MimoServeConnectionManager?

    package init(host: String = "127.0.0.1",
         port: Int = 4096,
         defaults: UserDefaults = .standard,
         databaseBridge: DatabaseBridge = .shared) {
        self.databaseBridge = databaseBridge
        self.registryHomeDirectory = Self.isRunningTests
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-test-home-\(UUID().uuidString)", isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser
        // Clean slate (user directive): provider rows, API keys and model
        // selections from an earlier project must never leak into this build (runs once).
        if !Self.isRunningTests {
            ProviderCleanSlateReset.runIfNeeded(defaults: defaults)
        }
        let initialHost = Self.isRunningTests
            ? host
            : (defaults.string(forKey: ServerProviderCatalogStore.hostKey)
                .flatMap { $0.isEmpty ? nil : $0 } ?? host)
        let initialPort = Self.isRunningTests
            ? port
            : (defaults.object(forKey: ServerProviderCatalogStore.portKey) as? Int ?? port)
        self.serverHost = initialHost
        self.serverPort = initialPort
        self.mimoClient = MimoServeClient(host: initialHost, port: initialPort)
        self.serverConnectionManager = MimoServeConnectionManager(client: mimoClient)
        self.defaults = defaults
        self.expandedSidebarChatIDs = SidebarChatExpansionStore.load(defaults: defaults)
        MyCoderAPIServer.appendLog("🆕 AppState.init: id=\(instanceID)")

        // Браузерная сессия AntiBrowser пошла в работу — сразу показываем
        // миниокно браузера (CHROMECAST), не дожидаясь конца вызова
        // (owner directive 2026-12-03).
        browserSessionObserver = NotificationCenter.default.addObserver(
            forName: .antiBrowserSessionDidStart, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.presentBrowserPanelForCurrentChat()
            }
        }

        // Load persisted values from the injected defaults domain
        selectedModel = defaults.string(forKey: "com.mycoder.selectedModel") ?? ""
        selectedProviderID = defaults.string(forKey: "com.mycoder.selectedProviderID") ?? ""
        // Миграция двух старых переключателей в один режим контекста.
        contextMode = ContextModeLogic.migrated(
            stored: defaults.string(forKey: ContextMode.storageKey),
            legacyPointContext: defaults.object(forKey: "com.mycoder.pointContextEnabled") as? Bool ?? true)
        showGoal = defaults.bool(forKey: "com.mycoder.showGoal")
        inputDropdownEnabled = defaults.object(forKey: "com.mycoder.inputDropdownEnabled") as? Bool ?? true
        selectedVariant = {
            if let saved = defaults.string(forKey: "com.mycoder.selectedVariant"), !saved.isEmpty {
                return saved
            }
            return "high"
        }()
        agentMode = {
            let raw = defaults.string(forKey: "com.mycoder.agentMode") ?? ""
            return AgentMode(rawValue: raw) ?? .build
        }()
        accessLevel = {
            let raw = defaults.string(forKey: "com.mycoder.accessLevel") ?? ""
            return AccessLevel(rawValue: raw) ?? .askBeforeChanges
        }()
        appTheme = {
            let raw = defaults.string(forKey: "com.mycoder.theme") ?? ""
            return AppTheme(rawValue: raw) ?? .dark
        }()
        appThemeMode = {
            let raw = defaults.string(forKey: "com.mycoder.themeMode") ?? ""
            return AppThemeMode(rawValue: raw) ?? .manual
        }()
        pinnedSidebarItemIDs = SidebarPinStore.load(defaults: defaults)
        openProjectTabIDs = defaults.stringArray(forKey: "com.mycoder.openProjectTabs") ?? []
        recentProjectTabIDs = defaults.stringArray(forKey: "com.mycoder.recentProjectTabs") ?? []
        openChatTabs = ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey))
        recentlyClosedChatTabs = ChatTabStripLogic.decode(
            defaults.data(forKey: ChatTabStripLogic.recentlyClosedDefaultsKey))
        // settings is already loaded by its own didSet-based persistence
        // Sync LocalizationRuntime with the loaded language
        LocalizationRuntime.currentLanguage = appLanguage

        providersObserver = NotificationCenter.default.addObserver(
            forName: .providersChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.providerCatalogRevision &+= 1
            }
        }

        subagentObserver = NotificationCenter.default.addObserver(
            forName: .subagentSessionChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshSubagentSessions()
                self?.reloadSidebarChildrenForSelectedProject()
            }
        }

        modelMetadataObserver = NotificationCenter.default.addObserver(
            forName: .modelMetadataChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.modelMetadataRevision &+= 1
            }
        }

        // Авто-тема: применяем сразу при запуске и дальше каждую минуту.
        startAutomaticThemeIfNeeded(isRunningTests: Self.isRunningTests)

        guard !Self.isRunningTests else { return }

        // Initialize database and perform migrations
        Task {
            await initializeDatabase()
            // Attempt server connection (non-blocking) — only when the user
            // explicitly connected to a server before. An automatic probe
            // would import another tool's provider catalog (user directive).
            if Self.serverConnectionEnabled(defaults: defaults) {
                serverConnectionManager?.attemptConnection()
            }
        }
    }
    
    /// Current session goal, shown in the TopBar (plan Раздел 5 Блок 1 п.9).

    // Сеттер не private: запись журнала живёт в AppState+WebPanel (лимит
    // 600 строк основного файла), других мест записи нет.
    @Published package var webBrowserActionJournal: [WebBrowserActionRecord] = WebBrowserActionJournal.load()

    /// User directive 2026-09-09: the web provider's live browser page must be
    /// VISIBLE inside the chat as a mini-preview while a web provider is
    /// selected — no hidden offscreen window. The panel shows the AntiBrowser
    /// cast of the provider's tab, which keeps its login, conversation and
    /// in-flight stream across requests; switching chats points the panel at
    /// that chat's tab, exactly like opening another tab of the same site.
    /// Non-web providers leave the panel untouched (it keeps showing the last
    /// web provider's page).
    @Published package var webBrowserPanelConfig: WebBrowserPanelConfig?

    /// Last web provider whose panel was shown. Hiding the panel clears
    /// `webBrowserPanelConfig` but keeps this id, so the top-bar Browser
    /// button can re-open the same tab (login and stream intact) even when the
    /// composer currently points at a non-web provider.
    @Published package var webBrowserLastProviderID: String?

    /// Always-on cast of the active browser tab. It survives hiding the chat
    /// panel, so the right-sidebar CHROMECAST PiP keeps showing the live page.
    package let webBrowserCast = WebBrowserCastStore()

    /// DI-шов для тестов `stopWebGeneration` вместо реальных синглтонов.
    /// nil в проде — поведение не меняется.
    package var webStopHook: (@MainActor (String) -> Bool)? = nil

    /// Web providers whose chat session has already been seeded with the tool
    /// preamble this app run — so we send the preamble only on the first turn
    /// (audit P2). Reset when the session is (re)started/logged out.
    package var webSessionStarted: Set<String> = []

    package static let providerConnectedCacheTTL: TimeInterval = 5
    package var providerConnectedCache: (key: String, value: Bool, at: Date)?

    /// Build the data context for the in-input command dropdown (plan Раздел 6).
    /// Serializes baseline builds and event-driven updates: two batches must
    /// never load the same snapshot, apply different changes and overwrite
    /// each other (last-writer-wins would silently lose an edit).
    package let projectIndexUpdateQueue = DispatchQueue(
        label: "com.mycoder.project-index-update",
        qos: .utility
    )
    package var projectFileIndexWatcher: ProjectFileIndexWatcher?
    package var projectFileIndexGeneration: UInt64 = 0
}
