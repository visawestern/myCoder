import Combine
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
        notificationObservers.removeAll()
        if !Self.isRunningTests {
            MyCoderAPIServer.appendLog("💀 AppState.deinit: id=\(instanceID)")
        }
    }
    /// The UserDefaults instance used for persistence (tests inject their own).
    package var defaults: UserDefaults = .standard {
        didSet {
            if oldValue !== defaults { server.accessConfigReadID = nil }
            layout.defaults = defaults
        }
    }
    /// Раскладка окна — свой владелец (книга, п. 3.2).
    package let layout = LayoutState()
    /// Only mounted presentation owners, not another process or action state.
    package let panelVisibilityRegistry = WorkspacePanelPresentationRegistry()
    package let workspaceSceneActionAdmission = WorkspaceSceneActionAdmissionRegistry()
    package private(set) var workspaceSceneProjectOwnershipEpoch = UUID()
    /// Связь с провайдерами — свой владелец (книга, п. 3.2).
    package let providerStatus = ProviderStatusState()
    let preferences: AppPreferencesState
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
    let sessionRecords = SessionRecordsState()
    /// Enable the in-input command palette dropdown (plan Раздел 6 Блок 3 п.30); saved across launches (M11).
    @Published package var inputDropdownEnabled = true { didSet { defaults.set(inputDropdownEnabled, forKey: "com.mycoder.inputDropdownEnabled") } }
    /// Paths the user explicitly left this session. Restarting the app forgets
    /// this, so an unfinished draft still gates chat after a relaunch.
    package var dismissedSpecWizardPaths: Set<String> = []
    @Published package var selectedModel = ""
    @Published package var selectedProviderID = ""
    @Published package var maxTokens = true
    @Published package var askBeforeChanges = true
    
    @Published package var customProviders: [CustomProvider] = [] {
        didSet { invalidateProviderConnectedCache() }
    }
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
            workspaceSceneProjectOwnershipEpoch = WorkspaceSceneBackendVisit.projectEpoch(
                workspaceSceneProjectOwnershipEpoch, oldID: oldValue?.id, oldPath: oldValue?.path,
                newID: selectedWorkspace?.id, newPath: selectedWorkspace?.path)
            if oldValue?.id != selectedWorkspace?.id || oldValue?.path != selectedWorkspace?.path {
                presentation.projectlessBindingSelectionGeneration = UUID()
                tabs.workspaceSelectionGeneration = UUID()
            }
            selectedWorkspaceDidChange(from: oldValue)
        }
    }
    @Published package var accessLevel: AccessLevel = .askBeforeChanges {
        didSet {
            guard !isSyncingAccessLevel else { return }
            defaults.set(accessLevel.rawValue, forKey: "com.mycoder.accessLevel")
            server.accessConfigReadID = nil
            guard serverConnected else { return }
            let client = mimoClient
            let level = accessLevel
            Task {
                guard mimoClient === client, accessLevel == level else { return }
                await applyAccessLevelToServer()
            }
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
    package let notificationService: NotificationService
    private var notificationChanges: AnyCancellable?
    let notificationObservers = AppStateNotificationObservers()
    /// Appearance is shared by workspace windows; selection and layout are not.
    package let themeController: AppThemeController
    private var themeChanges: AnyCancellable?
    private var languageChanges: AnyCancellable?

    package var mimoClient: MimoServeClient {
        didSet {
            if oldValue !== mimoClient {
                server.accessConfigReadID = nil
                server.routedRoleConnectionEpoch = UUID()
            }
        }
    }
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
    nonisolated static let isRunningTests: Bool = TestRunDetector.isRunningTests

    /// Sandbox root for auxiliary per-person files (audit log, legacy
    /// registry import) when running tests. Project state itself lives in the
    /// database, which is in-memory under the test runner.
    package let registryHomeDirectory: URL
    /// Navigation persistence only; other settings still use the original defaults domain.
    package let windowPersistence: WorkspaceWindowPersistenceScope


    package init(host: String = "127.0.0.1",
         port: Int = 4096,
         defaults: UserDefaults = .standard,
         databaseBridge: DatabaseBridge = .shared,
         environment: AppEnvironment? = nil,
         uiServices: AppUIServices? = nil,
         windowPersistence: WorkspaceWindowPersistenceScope = .primary,
         themeController: AppThemeController? = nil,
         preferences: AppPreferencesState? = nil,
         notificationService: NotificationService? = nil) {
        self.notificationService = notificationService ?? NotificationService()
        self.themeController = themeController ?? AppThemeController(defaults: defaults)
        self.windowPersistence = windowPersistence
        self.databaseBridge = databaseBridge
        // An explicitly supplied environment owns its dependencies; when
        // composing one here, the expected-task queue must use this window's database.
        self.environment = environment ?? AppEnvironment(internalModelDefaults: defaults,
                                                        expectedTaskDatabase: databaseBridge)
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
        self.preferences = preferences ?? AppPreferencesState(defaults: defaults)
        server.serverHost = initialHost
        server.serverPort = initialPort
        server.serverConnectionManager = MimoServeConnectionManager(client: mimoClient)
        sidebar.expandedSidebarChatIDs = SidebarChatExpansionStore.load(defaults: defaults)
        // The shared API log uses the real home, not the test registry home.
        if !Self.isRunningTests {
            MyCoderAPIServer.appendLog("🆕 AppState.init: id=\(instanceID)")
        }

        // Load persisted values from the injected defaults domain
        let launch = ProviderStartupSelection.read(defaults: defaults)
        selectedModel = launch.modelID
        selectedProviderID = launch.providerID
        // Recognize retired IDs even before ContentView loads the active catalog.
        if let saved = launch.customCatalog, let decoded = CustomProvider.decodeList(saved) {
            customProviders = decoded.providers.filter { !$0.type.supportsDirectAPI }
        }
        self.preferences.migrateInheritedContextMode(defaults: defaults)
        layout.defaults = defaults
        layout.persistence = windowPersistence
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
        // Restoring a preference must not schedule a PATCH against a future connection.
        let accessPreference = defaults.string(forKey: "com.mycoder.accessLevel") ?? ""
        _accessLevel = Published(initialValue: AccessLevel(rawValue: accessPreference) ?? .askBeforeChanges)
        pinnedSidebarItemIDs = SidebarPinStore.load(defaults: defaults)
        openProjectTabIDs = defaults.stringArray(forKey: windowPersistence.key(.openProjectTabs)) ?? []
        recentProjectTabIDs = defaults.stringArray(forKey: windowPersistence.key(.recentProjectTabs)) ?? []
        openChatTabs = ChatTabStripLogic.decode(defaults.data(forKey: windowPersistence.key(.openChatTabs)))
        recentlyClosedChatTabs = ChatTabStripLogic.decode(
            defaults.data(forKey: windowPersistence.key(.recentlyClosedChatTabs)))
        // Sync LocalizationRuntime with the loaded language
        LocalizationRuntime.currentLanguage = appLanguage

        self.uiServices.ceo.workspaceState = self
        installNotificationObservers()

        // Existing SwiftUI environment readers still receive appearance changes.
        // An injected controller is already owned by the process, not this scene.
        languageChanges = self.preferences.languageChanges.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        notificationChanges = self.notificationService.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        themeChanges = self.themeController.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        if themeController == nil && !Self.isRunningTests {
            self.themeController.start()
        }
    }
}
