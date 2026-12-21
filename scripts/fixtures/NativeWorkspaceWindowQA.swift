import AppKit
import Darwin
import Foundation
import class SQLite.Connection
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

/// Standalone fixture, not linked into the shipped app. See the hosted-only
/// runner: tests mount the production host from two ordinary SwiftUI scenes,
/// without running ContentView's server and app-wide startup side effects.
@main
@MainActor
struct NativeWorkspaceWindowQA: App {
    @StateObject private var fixture = WindowSceneFixture()

    var body: some Scene {
        WindowGroup(id: "qa-workspace") {
            WorkspaceWindowHost(registry: fixture.registry, makeState: { fixture.makeState() }) { state in
                WindowFixtureView(state: state, fixture: fixture)
            }
            .frame(width: 560, height: 320)
        }
        .commands {
            AppWindowUndoCommands(registry: fixture.registry)
        }
    }
}

@MainActor
private struct WindowFixtureView: View {
    let state: AppState
    let fixture: WindowSceneFixture
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var mountedState: AppState
    @Environment(AppEnvironment.self) private var mountedEnvironment

    var body: some View {
        Text(state.selectedSession?.title ?? "Synthetic scene")
            .task {
                guard mountedState === state, mountedEnvironment === state.environment else {
                    fixture.fail("the scene root did not inject the state it registered")
                }
                fixture.sceneAppeared(state) { openWindow(id: "qa-workspace") }
            }
    }
}

@MainActor
private final class WindowSceneFixture: ObservableObject {
    let registry = AppWindowRegistry()
    private let chatID = "same-synthetic-chat"
    private var created = 0
    private var databasePaths: [String] = []
    private var appeared: [AppState] = []
    private var startedAssertions = false

    init() {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path
        guard env["GITHUB_ACTIONS"] == "true", env["RUNNER_OS"] == "macOS",
              env["RUNNER_ENVIRONMENT"] == "github-hosted", env["MIMO_TEST_MODE"] == "1",
              TestRunDetector.isRunningTests, let expected = env["MYCODER_QA_ISOLATED_HOME"],
              expected == env["HOME"], expected == env["CFFIXED_USER_HOME"],
              !expected.isEmpty, home == URL(fileURLWithPath: expected).resolvingSymlinksInPath().path else {
            fail("native scene fixture requires a verified disposable hosted home")
        }
    }

    /// - Input: SwiftUI request for state of a new actual scene.
    /// - Output: AppState using a separate SQLite file under the verified disposable home.
    /// - What: creates a fixture only when the production host asks for its owner.
    /// - Dependencies: AppState, DatabaseBridge, SQLite.Connection, TestDefaults.
    func makeState() -> AppState {
        created += 1
        guard created <= 2 else { fail("the state factory ran more than once per scene") }
        let name = "scene-" + String(created)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let path = home.appendingPathComponent(name + ".sqlite").path
        let manager = DatabaseManager.createInMemory()
        guard let schema = manager.db else { fail("could not prepare the SQLite fixture schema") }
        do {
            let writer = try Connection(path)
            let backup = try schema.backup(usingConnection: writer)
            try backup.step()
            backup.finish()
            manager.db = writer
        } catch {
            fail("could not create a disposable SQLite fixture")
        }
        databasePaths.append(path)
        let bridge = DatabaseBridge(db: manager, projectHomeDirectory: home)
        bridge.createSession(id: chatID, projectId: ChatSession.standaloneProjectKey,
                             title: name, directory: ChatSession.standaloneProjectKey)
        guard bridge.sessionExistence(id: chatID) == true else { fail("fixture chat was not seeded") }
        let owner = AppState(defaults: TestDefaults(name), databaseBridge: bridge)
        owner.selectedSession = ChatSession(id: chatID, title: name, directory: ChatSession.standaloneProjectKey)
        return owner
    }

    /// - Input: mounted scene owner and the toolkit's window-opening action.
    /// - Output: none; begins assertions once two scene roots appear.
    /// - What: requests a second actual window, not a manually-created NSWindow.
    /// - Dependencies: SwiftUI OpenWindowAction, AppWindowRegistration.
    func sceneAppeared(_ state: AppState, openSecond: () -> Void) {
        guard !appeared.contains(where: { $0 === state }) else { return }
        appeared.append(state)
        if appeared.count == 1 {
            openSecond()
        } else if appeared.count == 2 && !startedAssertions {
            startedAssertions = true
            Task { await assertIsolation() }
        }
    }

    /// - Input: both mounted owners and the windows registered by their views.
    /// - Output: terminal pass/fail for this dedicated helper process.
    /// - What: exercises exact key-window dispatch, live turn isolation and native close.
    /// - Dependencies: NSApplication, AppWindowCommandRouter, TurnPhaseCenter.
    private func assertIsolation() async {
        await waitFor("both ordinary WindowGroup windows registered") { self.registry.liveStates().count == 2 }
        let a = appeared[0]
        let b = appeared[1]
        guard let first = NSApp.windows.first(where: { registry.state(for: $0) === a }),
              let second = NSApp.windows.first(where: { registry.state(for: $0) === b }),
              first !== second, created == 2,
              a.selectedSession?.id == chatID, b.selectedSession?.id == chatID,
              a.selectedSession?.title != b.selectedSession?.title,
              a.databaseBridge !== b.databaseBridge, __myCoderAppState == nil else {
            fail("two different mounted native owners were not established")
        }

        let firstTurn = a.environment.turnPhases.begin(sessionID: chatID, assistantID: "assistant")
        guard a.isStreaming, !b.isStreaming else { fail("first scene's turn crossed into the second") }
        let secondTurn = b.environment.turnPhases.begin(sessionID: chatID, assistantID: "assistant")
        guard !b.environment.turnPhases.isActive(firstTurn), !a.environment.turnPhases.isActive(secondTurn),
              a.environment.turnPhases.move(to: .cancelled, for: firstTurn), b.isStreaming else {
            fail("same-ID turns were not scoped to their scene")
        }

        let router = AppWindowCommandRouter(registry: registry)
        assertWindowDispatch(router, first: first, second: second, a: a, b: b)
        assertStoreOwnership(first: first, second: second, a: a, b: b)
        let focus = await checkNativeFocus(router, first: first, second: second, a: a, b: b)
        a.showSearch = false
        b.showSearch = false
        first.close()
        await waitFor("closed window released its exact lease") { self.registry.state(for: first) == nil }
        guard registry.state(for: second) === b, b.isStreaming, __myCoderAppState == nil else {
            fail("window close affected the unrelated owner or rewired the global API")
        }
        guard !router.perform(.showSearch, forKeyWindow: first),
              !router.perform(.showSearch, forKeyWindow: nil), !a.showSearch, !b.showSearch else {
            fail("a closed or missing key window dispatched to a workspace")
        }
        print("PASS: two ordinary WindowGroup scenes; exact registered dispatch and close; isolated same-ID work")
        print("PASS: each mounted window renamed only its own same-ID chat in reopened SQLite files")
        switch focus {
        case .verified:
            print("PASS: actual NSApp.keyWindow followed both workspace windows")
            exit(EXIT_SUCCESS)
        case .blockedByForeground:
            fail("native key-window focus unverified: hosted app was neither active nor frontmost")
        case .failedUndoMenu:
            fail("native Undo menu did not follow the selected chat of the active workspace")
        case .failed:
            fail("native key-window focus failed despite foreground or window capability")
        }
    }

    private enum FocusResult {
        case verified
        case blockedByForeground
        case failedUndoMenu
        case failed
    }

    /// - Input: ordinary mounted windows and their verified owners.
    /// - Output: none; fails on a broadcast or stale-window route.
    /// - What: tests the exact native window pointers independently of host focus.
    /// - Dependencies: AppWindowCommandRouter.
    private func assertWindowDispatch(_ router: AppWindowCommandRouter, first: NSWindow, second: NSWindow,
                                      a: AppState, b: AppState) {
        guard router.perform(.showSearch, forKeyWindow: first), a.showSearch, !b.showSearch else {
            fail("registered first window dispatched to the wrong scene")
        }
        a.showSearch = false
        guard router.perform(.showSearch, forKeyWindow: second), !a.showSearch, b.showSearch else {
            fail("registered second window dispatched to the wrong scene or broadcast")
        }
        b.showSearch = false
    }

    /// - Input: both mounted windows and the exact state objects registered by their views.
    /// - Output: two same-ID renames independently verified in the affected UI and reopened SQLite files.
    /// - What: exercises the real sidebar rename path against its window-owned store, not a mocked result.
    /// - Dependencies: AppWindowRegistry, AppState.renameSessionInDatabaseUI, SQLite.Connection.
    private func assertStoreOwnership(first: NSWindow, second: NSWindow, a: AppState, b: AppState) {
        guard databasePaths.count == 2, databasePaths[0] != databasePaths[1],
              let firstOwner = registry.state(for: first),
              let secondOwner = registry.state(for: second) else {
            fail("expected separate stores for both live windows")
        }
        assertStoredTitles(["scene-1", "scene-2"], a: a, b: b)
        secondOwner.renameSessionInDatabaseUI(id: chatID, title: "scene-2 renamed")
        assertStoredTitles(["scene-1", "scene-2 renamed"], a: a, b: b)
        firstOwner.renameSessionInDatabaseUI(id: chatID, title: "scene-1 renamed")
        assertStoredTitles(["scene-1 renamed", "scene-2 renamed"], a: a, b: b)
    }

    /// - Input: expected titles for the two same-ID rows, in mounted scene order.
    /// - Output: none; fails if either window or either reopened file is wrong.
    /// - What: confirms writes past in-memory caches using independent read-only connections.
    /// - Dependencies: AppState.selectedSession, SQLite.Connection.
    private func assertStoredTitles(_ expected: [String], a: AppState, b: AppState) {
        guard a.selectedSession?.title == expected[0], b.selectedSession?.title == expected[1] else {
            fail("sidebar rename crossed windows or left its own title unchanged")
        }
        do {
            let query = "SELECT title FROM sessions WHERE id = ?"
            for (path, title) in zip(databasePaths, expected) {
                let reader = try Connection(path, readonly: true)
                guard (try reader.scalar(query, chatID) as? String) == title else {
                    fail("sidebar rename crossed SQLite stores or did not persist")
                }
            }
        } catch {
            fail("could not reopen the disposable SQLite fixtures")
        }
    }

    /// - Input: both real scenes and the command router.
    /// - Output: strict key-window evidence or the actual reason it is unavailable.
    /// - What: checks actual AppKit focus and Undo enablement across A → B → A, without invoking Undo.
    /// - Dependencies: NSApplication, NSWorkspace, NSWindow, AppWindowUndoCommands.
    private func checkNativeFocus(_ router: AppWindowCommandRouter, first: NSWindow, second: NSWindow,
                                  a: AppState, b: AppState) async -> FocusResult {
        let registeredPolicy = NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        _ = await reached { NSApp.isActive }
        let savedFirstChat = a.selectedSession
        a.selectedSession = nil
        defer { a.selectedSession = savedFirstChat }
        for (index, window) in [first, second, first].enumerated() {
            window.makeKeyAndOrderFront(nil)
            guard await reached({ NSApp.keyWindow === window && window.isKeyWindow }) else {
                let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let isFrontmost = frontmostPID == getpid()
                print("Focus diagnostic: index=\(index) bundle=\(Bundle.main.bundleURL.pathExtension == "app") "
                    + "regular=\(registeredPolicy) active=\(NSApp.isActive) frontmost=\(isFrontmost) "
                    + "frontmostKnown=\(frontmostPID != nil) keyCapable=\(window.canBecomeKey) visible=\(window.isVisible) "
                    + "hasKeyWindow=\(NSApp.keyWindow != nil)")
                return !NSApp.isActive && !isFrontmost && window.canBecomeKey && window.isVisible
                    ? .blockedByForeground : .failed
            }
            let isSecond = window === second
            guard router.perform(.showSearch, forKeyWindow: NSApp.keyWindow),
                  a.showSearch == !isSecond, b.showSearch == isSecond else { return .failed }
            guard await reached({ self.undoMenuEnabled() == isSecond }) else {
                print("Undo menu diagnostic: selection enabled=\(isSecond); actual=\(String(describing: undoMenuEnabled()))")
                return .failedUndoMenu
            }
            a.showSearch = false
            b.showSearch = false
        }
        return .verified
    }

    /// - Input: none; the helper has mounted the real app command.
    /// - Output: its native enabled flag, or nil if the command did not render.
    /// - What: reads the same menu item as a user without invoking its file action.
    /// - Dependencies: NSApplication.mainMenu, NSMenu.
    private func undoMenuEnabled() -> Bool? {
        guard let menu = NSApp.mainMenu?.item(withTitle: L.t(AppLocalizationKey.locActions))?.submenu else {
            return nil
        }
        menu.update()
        return menu.item(withTitle: L.t(AppLocalizationKey.locUndoLastFileChange))?.isEnabled
    }

    /// - Input: observed AppKit predicate.
    /// - Output: predicate must become true within elapsed time.
    /// - What: waits for real attachment/focus events, never treats waiting as success.
    /// - Dependencies: ContinuousClock.
    private func waitFor(_ label: String, predicate: () -> Bool) async {
        guard await reached(predicate) else { fail(label) }
    }

    /// - Input: AppKit predicate for a bounded real observation.
    /// - Output: whether the observed state arrived, not a synthetic replacement.
    /// - What: allows the caller to distinguish unavailable foreground from an assertion failure.
    /// - Dependencies: ContinuousClock.
    private func reached(_ predicate: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while !predicate() {
            guard clock.now < deadline, !Task.isCancelled else { return false }
            do { try await clock.sleep(for: .milliseconds(20)) }
            catch { return false }
        }
        return true
    }

    /// - Input: a synthetic invariant that failed.
    /// - Output: exits only this helper process.
    /// - What: emits a bounded message and fails the native test.
    /// - Dependencies: Darwin.exit.
    func fail(_ label: String) -> Never {
        FileHandle.standardError.write(Data(("FAIL: " + label + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}
