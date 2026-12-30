#if DEBUG
import Foundation
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Mounted DynamicProperties for a single synthetic ordinary failure test.
/// The test obtains the installed panel once; no window/account access,
/// provider configuration, arbitrary command runner or normal chat body is admitted.
@MainActor
package final class MountedOrdinaryPartialFailureProbe {
    private let state: AppState
    private let store: MessageStore
    private let bridge: DatabaseBridge
    private let defaults: UserDefaults
    private let sessionID: String
    private var captured: ChatPanelView?
    private var consumed = false

    package init(state: AppState, store: MessageStore, bridge: DatabaseBridge,
                 defaults: UserDefaults, sessionID: String) {
        self.state = state
        self.store = store
        self.bridge = bridge
        self.defaults = defaults
        self.sessionID = sessionID
    }

    package var isReady: Bool { captured != nil && !consumed }

    /// - Input: the existing ChatPanelView body with its installed State wrappers.
    /// - Output: at most one test-only capture for exactly this synthetic owner.
    /// - What: refuses all production and nonmatching DB/default owners.
    /// - Dependencies: TestRunDetector, explicitly owned draft/DB stores.
    func capture(_ panel: ChatPanelView) {
        let variables = ProcessInfo.processInfo.environment
        let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
        let namespace = bridge.projectHomeDirectory.standardizedFileURL
        let memoryFixture = bridge.db.isInMemory && bridge.db.dbPath == ":memory:"
        let fileFixture = isPrivateReasoningStopDatabase(namedIn: namespace, variables: variables)
        guard TestRunDetector.isRunningTests, variables["MIMO_TEST_MODE"] == "1",
              variables["MYCODER_QA_NATIVE_ORDINARY_PARTIAL_FAILURE"] == "1",
              !consumed, panel.appState === state, panel.messageStore === store,
              state.defaults === defaults, state.databaseBridge === bridge,
              (store.dbBridge as? DatabaseBridge) === bridge,
              state.environment.drafts.hasExplicitDatabaseOwner(bridge.db),
              memoryFixture || fileFixture,
              namespace.lastPathComponent.hasPrefix("mycoder-ordinary-partial-fixture-"),
              namespace.deletingLastPathComponent() == temporary,
              state.registryHomeDirectory.lastPathComponent.hasPrefix("mycoder-test-home-"),
              state.registryHomeDirectory.deletingLastPathComponent().standardizedFileURL == temporary,
              state.selectedSessionID == sessionID, store.currentSessionID == sessionID,
              !state.serverConnected, !state.isLoading, panel.currentTask == nil else { return }
        captured = panel
    }

    /// - Input: the guarded synthetic fixture directory and explicit test opt-in.
    /// - Output: allow only the one prepared file owned by the mounted reasoning Stop test.
    /// - What: no new access for a normal mount, alternate database, or symlink outside that directory.
    /// - Dependencies: existing exact fixture owner checks, DatabaseStartupReadReceipt.
    private func isPrivateReasoningStopDatabase(namedIn directory: URL, variables: [String: String]) -> Bool {
        guard variables["MYCODER_QA_NATIVE_PROJECT_REASONING_STOP"] == "1",
              !bridge.db.isInMemory, bridge.db.startupReadReceipt != nil else { return false }
        let expected = directory.resolvingSymlinksInPath().appendingPathComponent("reasoning-stop.sqlite")
        let actual = URL(fileURLWithPath: bridge.db.dbPath).standardizedFileURL
        guard actual.path.utf8.elementsEqual(directory.appendingPathComponent("reasoning-stop.sqlite").path.utf8)
        else { return false }
        return actual.resolvingSymlinksInPath().path.utf8.elementsEqual(expected.path.utf8)
    }

    /// - Input: explicit test action, after the real native mount.
    /// - Output: installed local view value for one bounded scenario.
    /// - What: never evaluates a handler during rendering, never reruns a capture.
    /// - Dependencies: installed ChatPanelView and exact owner above.
    package func takeOnce() -> ChatPanelView? {
        guard !consumed, let captured else { return nil }
        consumed = true
        self.captured = nil
        return captured
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: disarms only this synthetic probe and releases its mounted capture.
    /// - Dependencies: local probe state only.
    package func clear() {
        consumed = true
        captured = nil
    }
}
#endif
