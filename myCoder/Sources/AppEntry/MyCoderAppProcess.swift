import AppKit
import Combine
import Foundation

extension WorkspaceWindowPersistenceScope {
    var restorationID: String {
        switch self {
        case .primary: return "primary"
        case .scene(let id): return id.uuidString
        }
    }
}

/// Process services outlive windows. WorkspaceWindowHost owns each AppState:
/// keeping only weak references here lets a closed scene release its UI.
@MainActor
final class MyCoderAppProcess: ObservableObject {
    @MainActor
    private final class Workspace {
        weak var state: AppState?
        let launch = AppLaunchCoordinator()
        var hydration: Task<Void, Never>?

        init(_ state: AppState) {
            self.state = state
        }
    }

    let providerAccount: AppProviderAccountScope
    private let databaseBridge: DatabaseBridge
    private let notifications: NotificationService
    private let defaults: UserDefaults
    private let console: ChatConsole
    private let preferences: AppPreferencesState
    private let workspaceServices: WorkspaceSharedServices
    private var theme: AppThemeController?
    private var workspaces: [Workspace] = []
    private var launched = false
    private var multipleWindows = false
    private var installedServices = false

    init(defaults: UserDefaults = .standard, databaseBridge: DatabaseBridge = .shared) {
        self.defaults = defaults
        notifications = NotificationService(defaults: defaults)
        preferences = AppPreferencesState(defaults: defaults)
        self.databaseBridge = databaseBridge
        workspaceServices = WorkspaceSharedServices(database: databaseBridge.db)
        providerAccount = AppProviderAccountScope(defaults: defaults)
        console = ChatConsole(store: GenerationLogStore(), fileSink: TestRunDetector.isRunningTests ? nil :
            .appLogs(homeDirectory: FileManager.default.homeDirectoryForCurrentUser))
    }

    /// - Input: a scene restoration hint, if supplied by SwiftUI.
    /// - Output: a new owner for navigation, panels, subscriptions and generation.
    /// - What: shares only storage, appearance, log writer and provider account.
    /// - Dependencies: AppState, AppEnvironment, WorkspaceWindowPersistenceScope.
    func makeWorkspaceState(restoring hint: String? = nil) -> AppState {
        workspaces.removeAll { $0.state == nil }
        let first = !launched
        launched = true
        multipleWindows = multipleWindows || !workspaces.isEmpty
        let desired: WorkspaceWindowPersistenceScope = hint.flatMap(UUID.init(uuidString:))
            .map(WorkspaceWindowPersistenceScope.scene) ?? .primary
        let collision = workspaces.contains { $0.state?.windowPersistence == desired }
        let scope: WorkspaceWindowPersistenceScope = collision ? .scene(UUID()) : desired
        let environment = AppEnvironment(
            console: console,
            internalModelDefaults: defaults, expectedTaskDatabase: databaseBridge,
            markInterruptedTasks: first && !TestRunDetector.isRunningTests,
            providerAccount: providerAccount, workspaceServices: workspaceServices)
        let state = AppState(defaults: defaults, databaseBridge: databaseBridge, environment: environment,
                             windowPersistence: scope, themeController: theme, preferences: preferences,
                             notificationService: notifications)
        theme = state.themeController
        let workspace = Workspace(state)
        workspaces.append(workspace)
        guard !TestRunDetector.isRunningTests else { return state }
        state.sidebar.localStartupReads.begin()
        workspace.hydration = workspace.launch.startOnce(
            recover: {
                guard first else { return }
                Self.recoverDatabase(home: state.registryHomeDirectory, database: state.databaseBridge.db,
                                     language: state.appLanguage)
            },
            hydrate: {
                defer { state.sidebar.localStartupReads.finish() }
                await state.initializeDatabase()
            },
            reconnect: { state.restoreOptedInServerConnectionAfterLaunch() }
        )
        return state
    }

    /// - Input: any native window in the paste responder chain.
    /// - Output: true while any scene still knows this exact window.
    /// - What: rejects pasting through an old or suspended registration.
    /// - Dependencies: WorkspaceSceneActionAdmissionRegistry.
    func hasWorkspaceAttachment(for window: NSWindow) -> Bool {
        workspaces.contains { $0.state?.workspaceSceneActionAdmission.hasWorkspaceAttachment(for: window) == true }
    }

    /// - Input: currently focused windows from front to back and the live registry.
    /// - Output: the active workspace or the only remaining unambiguous owner.
    /// - What: resolves anew for each request, ignoring closed and detached scenes.
    /// - Dependencies: AppWindowRegistry.
    static func apiOwner(in registry: AppWindowRegistry, windows: [NSWindow]) -> AppState? {
        for window in windows {
            var candidate: NSWindow? = window
            var visited = Set<ObjectIdentifier>()
            while let current = candidate, visited.insert(ObjectIdentifier(current)).inserted {
                if let state = registry.state(for: current) { return state }
                candidate = current.sheetParent ?? current.parent
            }
        }
        let live = registry.liveStates()
        return live.count == 1 ? live.first : nil
    }

    /// - Input: state and exact-window registry of the mounted scene.
    /// - Output: none.
    /// - What: installs scene events independently and binds one process listener.
    /// - Dependencies: AppEventBus, MyCoderAPIServer, StuckCursorFix and PromptArchiveService.
    func workspaceDidAppear(_ state: AppState, registry: AppWindowRegistry) {
        state.environment.events.install(appState: state)
        guard !TestRunDetector.isRunningTests else { return }
        if !installedServices {
            installedServices = true
            StuckCursorFix.install()
            MyCoderAPIServer.shared.appStateProvider = { [weak registry] in
                guard let registry else { return nil }
                let focused = [NSApp.keyWindow, NSApp.mainWindow].compactMap { $0 }
                return Self.apiOwner(in: registry, windows: focused + NSApp.orderedWindows)
            }
        }
        // start is idempotent and retries if a previous listener failed.
        MyCoderAPIServer.shared.start()
        let promptArchive = state.environment.promptArchive
        DispatchQueue.global(qos: .utility).async {
            promptArchive.preloadIfNeeded()
        }
    }

    /// - Input: the state of the exact newly focused workspace.
    /// - Output: a refresh task if another workspace could have updated storage.
    /// - What: picks up shared catalog changes without replaying selection restoration.
    /// - Dependencies: AppState database and sidebar reads.
    @discardableResult
    func workspaceDidBecomeKey(_ state: AppState) -> Task<Void, Never>? {
        guard multipleWindows, let workspace = workspaces.first(where: { $0.state === state }) else { return nil }
        return Task { [weak state] in
            await workspace.hydration?.value
            guard let state else { return }
            await state.loadProjectsFromDatabase(preservingTasks: true)
            state.reloadSidebarChildrenForSelectedProject()
            if state.selectedWorkspace != nil { state.refreshSidebarProjectlessSessions() }
        }
    }

    /// - Input: state of the ordinary workspace that mounted its content.
    /// - Output: none.
    /// - What: overlapping mounts join only this window's own pending load.
    /// - Dependencies: AppLaunchCoordinator, AppState.loadWorkspaceInitialContent.
    func loadWorkspaceContent(_ state: AppState) async {
        guard let workspace = workspaces.first(where: { $0.state === state }) else { return }
        let task = workspace.launch.startWorkspaceLoad {
            await workspace.hydration?.value
            await state.loadWorkspaceInitialContent()
        }
        await task.value
    }

    /// Process-only recovery must not run when a second window hydrates from
    /// storage: an active goal might still be running in the first window.
    /// - Input: registry home, owning database, current app language.
    /// - Output: none.
    /// - What: import legacy registry, schedule maintenance, and pause goals left running at relaunch.
    /// - Dependencies: `ProjectRegistryStore`, `GoalStore`, `AppTerminationLogic`, `GoalService`.
    @MainActor
    private static func recoverDatabase(home: URL, database: DatabaseManager, language: AppLanguage) {
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: start")
        ProjectRegistryStore.importLegacyJSON(homeDirectory: home, store: database)
        database.performMaintenanceIfNeeded()
        MyCoderAPIServer.appendLog("🧭 initializeDatabase: maintenance kicked off")

        let reason = AppTerminationLogic.launchPauseReason(language: language)
        let count = GoalStore.pauseActiveGoalsForLaunch(homeDirectory: home, reason: reason)
        if count > 0 {
            GoalService.notifyChanged()
            MyCoderAPIServer.appendLog("🧭 goals paused at launch: \(count)")
        }
    }
}
