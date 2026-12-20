import SwiftUI
import Foundation
import AppKit

/// Состояние приложения: проект, чаты, провайдеры и всё, за чем следит UI.
///
/// Хранимые свойства здесь, поведение — в соседних файлах-расширениях.
///
/// Класс изолирован на главном акторе: состояние UI читается и пишется только
/// с главного потока, ни одно правило не видит наполовину обновлённое состояние.
@MainActor
package class AppState: ObservableObject {
    package let instanceID = UUID().uuidString.prefix(8)
    deinit {
        let observers = [subagentObserver, providersObserver, modelMetadataObserver, browserSessionObserver]
        for observer in observers.compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        if !Self.isRunningTests {
            MyCoderAPIServer.appendLog("💀 AppState.deinit: id=\(instanceID)")
        }
    }
    /// The UserDefaults instance used for persistence (tests inject their own).
    package var defaults: UserDefaults = .standard {
        didSet { layout.defaults = defaults }
    }
    /// Раскладка окна — свой владелец (книга, п. 3.2).
    package let layout = LayoutState()
    /// Связь с провайдерами — свой владелец (книга, п. 3.2).
    package let providerStatus = ProviderStatusState()
    package let generation = GenerationState()
    package let git = GitPanelState()
    package let sidebar = SidebarState()
    package let presentation = PresentationState()
    package let routing = RoutingState()
    package let tabs = WorkspaceTabsState()
    package let server = ServerConnectionState()
    package let webSession = WebSessionState()
    package let fileIndex = ProjectFileIndexState()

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
            if oldValue?.id != selectedSession?.id {
                presentation.projectlessBindingSelectionGeneration = UUID()
                hideSpecWizardIfHostLeft()
            }
            // Режим контекста — на каждый чат: применяем сохранённый режим сессии.
            applyContextModeForSelectedSession()
        }
    }
    /// Enable the in-input command palette dropdown (plan Раздел 6 Блок 3 п.30); saved across launches (M11).
    @Published package var inputDropdownEnabled = true { didSet { defaults.set(inputDropdownEnabled, forKey: "com.mycoder.inputDropdownEnabled") } }
    /// Paths the user explicitly left this session. Restarting the app forgets
    /// this, so an unfinished draft still gates chat after a relaunch.
    package var dismissedSpecWizardPaths: Set<String> = []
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

    @Published package var selectedModel = ""
    @Published package var selectedProviderID = ""
    @Published package var maxTokens = true
    @Published package var askBeforeChanges = true
    
    @Published package var customProviders: [CustomProvider] = []
    /// Bumped whenever a local/web provider config or custom-provider list is
    /// saved. Provider options are computed from disk-backed stores, so without
    /// this SwiftUI would not re-render the chat model menu after a Settings
    /// refresh (plan Раздел 1 п.3).
    @Published package var providerCatalogRevision = 0
    /// Bumped whenever a manual model-metadata override changes. The context
    /// badge reads `ModelMetadataStore` directly, so SwiftUI needs a published
    /// signal to recalculate the window right after a Settings edit (C6).
    @Published package internal(set) var modelMetadataRevision = 0


    @Published package var workspaces: [Workspace] = []
    /// Lightweight registry snapshot used to reconcile sidebar visibility with
    /// Storage archive actions without hiding an unknown legacy workspace.
    @Published package var projectRegistryEntries: [ProjectRegistryEntry] = []
    package var isNavigatingHistory = false
    
    /// Guards navigationHistory/navigationIndex mutations. The `selectedWorkspace`
    /// didSet can fire from any thread (tests, background init tasks), so the
    /// truncate+append must be atomic or removeSubrange races into an
    /// out-of-range fatal error (Round 10 crash, still reproduced under parallel
    /// test runs — now fixed with a real lock, not just a bounds check).
    package let navigationLock = NSLock()
    
    @Published package var selectedWorkspace: Workspace? {
        didSet {
            if oldValue?.id != selectedWorkspace?.id || oldValue?.path != selectedWorkspace?.path {
                presentation.projectlessBindingSelectionGeneration = UUID()
            }
            selectedWorkspaceDidChange(from: oldValue)
        }
    }
    @Published package var settings: AppSettings {
        didSet {
            settings.save(to: defaults)
            // The process proxy belongs to the production settings domain.
            if !Self.isRunningTests && defaults === UserDefaults.standard {
                ModelProxyRotation.shared.update(text: settings.httpProxy)
            }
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
    @Published package var pendingQuestionRequest: PendingQuestionRequest?
    @Published package var notificationService = NotificationService()
    var providersObserver: NSObjectProtocol? = nil
    var subagentObserver: NSObjectProtocol? = nil
    var modelMetadataObserver: NSObjectProtocol? = nil
    /// Kept so `deinit` can remove it (audit 2026-12-11, F58).
    var browserSessionObserver: NSObjectProtocol? = nil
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
    
    // Database integration. Production defaults to the shared bridge; tests
    // and embedders can provide isolated storage per AppState instance.
    package let databaseBridge: DatabaseBridge
    /// Сервисы приложения (книга, п. 3.4): создаются здесь один раз и
    /// передаются вниз — вью получают их из окружения SwiftUI, ход и
    /// инструменты — параметрами.
    nonisolated package let environment: AppEnvironment
    /// Сервисы окна из слоя интерфейса (пул текстовых view, мастер ТЗ,
    /// вставка, CEO, удалённый доступ) — свои у каждого `AppState`.
    package let uiServices: AppUIServices

    /// Audit 2026-09-13 (user DB pollution): the XCTest check missed
    /// swift-testing runs entirely — `swift test` does NOT link XCTest into
    /// the runner process, so the old detector returned false in CI/local
    /// `swift test`. The shared `TestRunDetector` now also probes the
    /// swift-testing runtime classes.
    nonisolated private static let isRunningTests: Bool = TestRunDetector.isRunningTests

    /// Sandbox root for auxiliary per-person files (audit log, legacy
    /// registry import) when running tests. Project state itself lives in the
    /// database, which is in-memory under the test runner.
    package let registryHomeDirectory: URL


    package init(host: String = "127.0.0.1",
         port: Int = 4096,
         defaults: UserDefaults = .standard,
         databaseBridge: DatabaseBridge = .shared,
         environment: AppEnvironment? = nil,
         uiServices: AppUIServices? = nil) {
        self.databaseBridge = databaseBridge
        self.environment = environment ?? AppEnvironment(internalModelDefaults: defaults)
        self.uiServices = uiServices ?? AppUIServices()
        self.registryHomeDirectory = Self.isRunningTests
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("mycoder-test-home-\(UUID().uuidString)", isDirectory: true)
            : FileManager.default.homeDirectoryForCurrentUser
        let initialHost = Self.isRunningTests
            ? host
            : (defaults.string(forKey: ServerProviderCatalogStore.hostKey)
                .flatMap { $0.isEmpty ? nil : $0 } ?? host)
        let initialPort = Self.isRunningTests
            ? port
            : (defaults.object(forKey: ServerProviderCatalogStore.portKey) as? Int ?? port)
        self.mimoClient = MimoServeClient(host: initialHost, port: initialPort)
        self.defaults = defaults
        self._settings = Published(wrappedValue: AppSettings.load(from: defaults))
        server.serverHost = initialHost
        server.serverPort = initialPort
        server.serverConnectionManager = MimoServeConnectionManager(client: mimoClient)
        sidebar.expandedSidebarChatIDs = SidebarChatExpansionStore.load(defaults: defaults)
        // The shared API log uses the real home, not the test registry home.
        if !Self.isRunningTests {
            MyCoderAPIServer.appendLog("🆕 AppState.init: id=\(instanceID)")
        }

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
        let launch = ProviderStartupSelection.read(defaults: defaults)
        selectedModel = launch.modelID
        selectedProviderID = launch.providerID
        // Recognize retired IDs even before ContentView loads the active catalog.
        if let saved = launch.customCatalog, let decoded = CustomProvider.decodeList(saved) {
            customProviders = decoded.providers.filter { !$0.type.supportsDirectAPI }
        }
        // Миграция двух старых переключателей в один режим контекста.
        contextMode = ContextModeLogic.migrated(
            stored: defaults.string(forKey: ContextMode.storageKey),
            legacyPointContext: defaults.object(forKey: "com.mycoder.pointContextEnabled") as? Bool ?? true)
        layout.defaults = defaults
        layout.restore()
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
        // Sync LocalizationRuntime with the loaded language
        LocalizationRuntime.currentLanguage = appLanguage

        installNotificationObservers()

        // Авто-тема: применяем сразу при запуске и дальше каждую минуту.
        startAutomaticThemeIfNeeded(isRunningTests: Self.isRunningTests)

        guard !Self.isRunningTests else { return }

        startDatabaseAndServerConnection()
    }
}
