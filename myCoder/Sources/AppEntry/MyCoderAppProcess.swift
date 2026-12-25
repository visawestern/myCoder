import Combine
import Foundation

/// Owns process startup, not selection changes in a workspace window.
/// Keeps an explicit primary owner for the existing API and launch recovery;
/// a different scene cannot switch their owning AppState.
final class MyCoderAppProcess: ObservableObject {
    let appState: AppState
    /// Same-account scenes and the primary API owner must use this scope.
    let providerAccount: AppProviderAccountScope
    let objectWillChange: ObservableObjectPublisher
    private let launch: AppLaunchCoordinator

    @MainActor
    init() {
        let launch = AppLaunchCoordinator()
        let isTesting = TestRunDetector.isRunningTests
        let fileConsole = isTesting ? nil : ChatConsole(
            store: GenerationLogStore(),
            fileSink: .appLogs(homeDirectory: FileManager.default.homeDirectoryForCurrentUser))
        let providerAccount = AppProviderAccountScope()
        let state = AppState(environment: AppEnvironment(
            console: fileConsole,
            markInterruptedTasks: !isTesting,
            providerAccount: providerAccount
        ))
        self.providerAccount = providerAccount
        self.appState = state
        // The App's menus still observe the exact publisher they did before
        // the wrapper; no copy or notification relay changes their updates.
        self.objectWillChange = state.objectWillChange
        self.launch = launch

        guard !isTesting else { return }
        // Gate passive sidebar reads before any window can mount its list.
        state.sidebar.localStartupReads.begin()
        launch.startOnce(
            recover: {
                Self.recoverDatabase(home: state.registryHomeDirectory, database: state.databaseBridge.db,
                                     language: state.appLanguage)
            },
            hydrate: {
                // Release local reads even if hydration yields no usable tree.
                // The opt-in reconnect callback remains independent.
                defer { state.sidebar.localStartupReads.finish() }
                await state.initializeDatabase()
            },
            reconnect: { state.restoreOptedInServerConnectionAfterLaunch() }
        )
    }

    /// - Input: the state of the workspace SwiftUI actually mounted.
    /// - Output: no return value.
    /// - What: installs window event subscriptions and leaves the existing API bound to the primary owner.
    /// - Dependencies: AppEventBus, MyCoderAPIServer, StuckCursorFix and PromptArchiveService.
    @MainActor
    func workspaceDidAppear(_ state: AppState) {
        let isPrimary = state === appState
        if isPrimary {
            __myCoderAppState = appState
        }
        StuckCursorFix.install()
        state.environment.events.install(appState: state)
        guard isPrimary else { return }
        // Preserve the existing retry on a later primary appearance if the
        // listener could not start. Secondary focus/mount never starts it.
        MyCoderAPIServer.shared.start()
        let promptArchive = state.environment.promptArchive
        DispatchQueue.global(qos: .utility).async {
            promptArchive.preloadIfNeeded()
        }
        // The browser engine remains lazy; opening the workspace never starts it.
    }

    /// - Input: state of the ordinary workspace that mounted its content.
    /// - Output: none; waits for the process's current content load.
    /// - What: coalesces only overlapping mounts of the existing primary state;
    ///   later requests still retry the original load if needed.
    /// - Dependencies: AppLaunchCoordinator, AppState.loadWorkspaceInitialContent.
    @MainActor
    func loadWorkspaceContent(_ state: AppState) async {
        guard state === appState else { return }
        let task = launch.startWorkspaceLoad {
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
