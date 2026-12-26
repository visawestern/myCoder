import AppKit
import Combine
import SwiftUI
import Testing
@testable import myCoder
@testable import MyCoderUI
import MyCoderTestSupport

/// AppKit must attach both production hosts without stealing focus from a
/// developer's windows. The real WindowGroup uses the same state factory.
@MainActor
private final class WorkspaceFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct MyCoderWorkspaceWindowsTests {
    @Test func twoLiveWorkspacesRouteSelectionsCommandsAndAPIThroughClose() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let defaults = TestDefaults("live-window-owners")
        defer { defaults.removeDomain() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: root)
        for project in ["alpha", "beta"] {
            let path = root.appendingPathComponent(project).path
            bridge.upsertProject(id: project, name: project, path: path, gitRemote: nil, gitBranch: nil)
            bridge.createSession(id: project + "-chat", projectId: path, title: project, directory: path)
        }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let registry = AppWindowRegistry()
        let first = mount(process, registry, x: -18000)
        let second = mount(process, registry, x: -19000)
        defer {
            if first.isVisible { first.close() }
            second.close()
        }
        let a = try await registeredOwner(first, registry)
        let b = try await registeredOwner(second, registry)
        #expect(a !== b)
        #expect(a.databaseBridge === bridge && b.databaseBridge === bridge)
        #expect(a.environment !== b.environment && a.uiServices !== b.uiServices)
        #expect(a.environment.approvals !== b.environment.approvals)
        #expect(a.environment.quotaGate === b.environment.quotaGate)
        #expect(a.environment.internalModels === b.environment.internalModels)
        #expect(a.themeController === b.themeController)
        #expect(a.windowPersistence != b.windowPersistence)
        #expect(process.hasWorkspaceAttachment(for: first) && process.hasWorkspaceAttachment(for: second))
        try await select("alpha", in: a)
        try await select("beta", in: b)
        a.layout.showGoal = true
        b.layout.consoleVisible = true
        b.layout.showTerminal = true
        #expect(a.selectedWorkspace?.id == "alpha" && a.selectedSession?.id == "alpha-chat")
        #expect(b.selectedWorkspace?.id == "beta" && b.selectedSession?.id == "beta-chat")
        #expect(a.showGoal && !b.showGoal && !a.showTerminal && b.showTerminal)
        let menu = AppWindowCommandRouter(registry: registry, admitsScene: { window, state in
            state.workspaceSceneActionAdmission.allowsActiveBackend(for: window, state: state)
        }, admitsSharedPresentation: { window, state in
            state.workspaceSceneActionAdmission.allowsPrimaryPresentation(for: window, state: state)
        })
        #expect(menu.perform(.showSearch, forKeyWindow: second))
        #expect(!a.showSearch && b.showSearch)
        #expect(menu.perform(.newTask, forKeyWindow: first))
        #expect(a.selectedSession == nil && b.selectedSession?.id == "beta-chat")
        #expect(!menu.canUndo(focusedOwner: a, forKeyWindow: second))
        #expect(menu.canUndo(focusedOwner: b, forKeyWindow: second))

        let server = MyCoderAPIServer()
        server.appStateProvider = { MyCoderAppProcess.apiOwner(in: registry, windows: [first, second]) }
        #expect(server.currentAppState() === a)
        #expect(MyCoderAppProcess.apiOwner(in: registry, windows: [second, first]) === b)
        #expect(MyCoderAppProcess.apiOwner(in: registry, windows: []) == nil)
        _ = await server.handleAction(body: #"{"action":"app.goal.toggle","params":{"visible":false}}"#)
        #expect(!a.showGoal && b.layout.consoleVisible)
        let added = root.appendingPathComponent("added").path
        a.databaseBridge.upsertProject(id: "added", name: "Added", path: added, gitRemote: nil, gitBranch: nil)
        first.close()
        #expect(registry.state(for: first) == nil && registry.liveStates().count == 1)
        #expect(!menu.perform(.newTask, forKeyWindow: first))
        #expect(server.currentAppState() === b)
        #expect(MyCoderAppProcess.apiOwner(in: registry, windows: []) === b)
        await process.workspaceDidBecomeKey(b)?.value
        #expect(Set(b.workspaces.map(\.id)) == ["alpha", "beta", "added"])
        #expect(b.workspaces.first { $0.id == "beta" }?.tasks.map(\.id) == ["beta-chat"])
        #expect(b.selectedWorkspace?.id == "beta" && b.selectedSession?.id == "beta-chat")
        #expect(b.layout.consoleVisible && b.showTerminal)
        _ = await server.handleAction(body: #"{"action":"app.goal.toggle","params":{"visible":true}}"#)
        #expect(!a.showGoal && b.showGoal && !b.layout.consoleVisible)
        #expect(menu.perform(.newTask, forKeyWindow: second))
        #expect(b.selectedSession == nil)
        second.close()
        #expect(server.currentAppState() == nil)
    }

    @Test func restorationIsNamespacedAndDuplicateHintsCannotSharePreferences() throws {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("window-restoration")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let primary = process.makeWorkspaceState()
        let other = process.makeWorkspaceState()
        let hint = other.windowPersistence.restorationID
        #expect(primary.windowPersistence == .primary && other.windowPersistence != .primary)
        #expect(process.makeWorkspaceState(restoring: hint).windowPersistence != other.windowPersistence)
        primary.showGoal = true
        other.showGoal = true
        other.showGoal = false
        other.layout.consolePlacement = .bottomPanel
        let next = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let restored = next.makeWorkspaceState(restoring: hint)
        let first = next.makeWorkspaceState(restoring: primary.windowPersistence.restorationID)
        #expect(restored.windowPersistence == other.windowPersistence && first.windowPersistence == .primary)
        #expect(first.showGoal && !restored.showGoal)
        #expect(first.layout.consolePlacement == .rightSidebar && restored.layout.consolePlacement == .bottomPanel)
    }

    @Test func routedNotificationsStayInsideTheOwningEnvironmentEvenForTheSameChat() async throws {
        try #require(TestRunDetector.isRunningTests)
        let defaults = TestDefaults("window-notifications")
        defer { defaults.removeDomain() }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        a.selectedSession = ChatSession(id: "shared-chat")
        b.selectedSession = ChatSession(id: "shared-chat")
        let cases: [(String, [String: Any], Notification.Name)] = [
            ("composer.input", ["text": "draft"], .composerInputRequested),
            ("question.answer", ["answers": [["yes"]]], .submitPlanQuestionAnswers),
            ("context.compaction.stop", [:], .apiCompactionControlRequested),
            ("chat.rollback", ["messageId": "message"], .rollbackRequested),
            ("toolApproval.resolve", ["id": "item", "approved": false], .localToolApprovalResolved)
        ]
        for (action, params, name) in cases {
            var recipients: [String] = []
            let left = NotificationCenter.default.publisher(for: name, object: a.environment)
                .sink { _ in recipients.append("a") }
            let right = NotificationCenter.default.publisher(for: name, object: b.environment)
                .sink { _ in recipients.append("b") }
            defer { left.cancel(); right.cancel() }
            _ = try await AppActionRouter.shared.perform(action: action, params: params, appState: b)
            #expect(recipients == ["b"], "unexpected notification recipient for \(action)")
        }
        #expect(a.uiServices.ceo.workspaceState === a && b.uiServices.ceo.workspaceState === b)
        let claim = APISendClaim(b)
        #expect(!claim.take(a) && claim.take(b) && !claim.take(b))
    }

    @Test func siblingWindowCannotInterruptOrRepairAnotherWindowsTurn() async throws {
        let defaults = TestDefaults("live-shared-turn")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        let chat = "same-chat"
        bridge.createSession(id: chat, projectId: "/sample", title: "Sample", directory: "/sample")
        a.selectedSession = ChatSession(id: chat)
        b.selectedSession = ChatSession(id: chat)
        b.sessions = [ChatSession(id: chat)]
        let activity = a.environment.workspaceActivity
        let owner = a.environment.turnPhases
        let sibling = b.environment.turnPhases
        let outer = try #require(activity.reserve(chat, for: owner))
        let inner = try #require(activity.reserve(chat, for: owner))
        #expect(activity.reserve(chat, for: sibling) == nil)
        #expect(!b.environment.isBusyInAnotherWindow("other-chat"))
        #expect(!b.environment.isBusyInAnotherWindow(nil))
        #expect(!a.environment.isBusyInAnotherWindow(chat))
        activity.release(chat, token: inner)
        activity.release("other-chat", token: outer)
        #expect(b.environment.isBusyInAnotherWindow(chat))
        let turn = a.beginGeneration(sessionID: chat, assistantID: "in-progress")
        activity.release(chat, token: outer)
        #expect(activity.activeElsewhere(outside: sibling) == [chat])
        #expect(activity.activeElsewhere(outside: owner).isEmpty)
        #expect(b.environment.isBusyInAnotherWindow(chat))
        let partial = Message(id: "in-progress", role: .assistant, content: "partial", isFinished: false)
        bridge.saveMessage(partial, sessionId: chat)
        let store = MessageStore(bridge: bridge, historyTurnPhases: sibling)
        store.loadFromDatabase(sessionId: chat)
        #expect(store.messages.first?.wasInterrupted == false)
        #expect(bridge.loadMessages(sessionId: chat).first?.isFinished == false)
        let refused = MyCoderAPIServer.dispatchAPISend(appState: b, providerId: nil, modelId: nil,
                                                       chatId: chat, message: "must not append")
        guard case .failure(.busy) = refused else {
            Issue.record("a sibling send must be refused before selecting a different target")
            return
        }
        b.shellActionNotice = "Prior unrelated notice"
        b.deleteSessionInDatabaseUI(id: chat)
        #expect(b.shellActionNotice == "Prior unrelated notice")
        #expect(bridge.loadMessages(sessionId: chat).map(\.content) == ["partial"])
        #expect(owner.isActive(turn))
        guard a.endGeneration(turn) else { Issue.record("owner lost its live turn"); return }
        bridge.saveMessage(Message(id: "in-progress", role: .assistant, content: "finished", isFinished: true),
                           sessionId: chat)
        store.reconcileWorkspaceTurn(sessionID: chat)
        #expect(store.messages.map(\.content) == ["finished"])
        #expect(!b.environment.isBusyInAnotherWindow(chat))
        #expect(b.shellActionNotice == "Prior unrelated notice")
        let next = try #require(activity.reserve(chat, for: sibling))
        activity.release(chat, token: outer)
        #expect(a.environment.isBusyInAnotherWindow(chat))
        activity.release(chat, token: next)
        #expect(!a.environment.isBusyInAnotherWindow(chat))
    }

    @Test func onlyLaunchingWindowReceivesTheGoalAndTheBoundChatWins() throws {
        let defaults = TestDefaults("goal-delivery")
        defer { defaults.removeDomain() }
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { _ = AppLog.attempt("Remove goal fixture") { try FileManager.default.removeItem(at: home) } }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        let goal = UserGoal(title: "Compare the two buttons", chatID: "bound")
        try GoalStore.upsert(goal, homeDirectory: home)
        let previous = GoalStore.load(homeDirectory: home)
        var receipts: [String] = []
        let left = NotificationCenter.default.publisher(for: .apiSendRequested, object: a.environment)
            .sink { _ in receipts.append("a") }
        let right = NotificationCenter.default.publisher(for: .apiSendRequested, object: b.environment)
            .sink { note in
                if note.userInfo?["chatId"] as? String == "bound", note.userInfo?["goalLaunch"] as? Bool == true {
                    receipts.append("b")
                }
            }
        defer { left.cancel(); right.cancel() }
        let turn = a.beginGeneration(sessionID: "bound")
        #expect(!b.environment.launchWorkspaceGoal(goalID: goal.id, homeDirectory: home, language: .english,
                                                   fallbackChatID: "different"))
        #expect(receipts.isEmpty)
        #expect(GoalStore.load(homeDirectory: home) == previous)
        #expect(a.endGeneration(turn))
        #expect(b.environment.launchWorkspaceGoal(goalID: goal.id, homeDirectory: home, language: .english,
                                                  fallbackChatID: "different"))
        #expect(receipts == ["b"])
        #expect(GoalStore.load(homeDirectory: home).first?.state == .active)
    }

    @Test func closingWorkspaceReleasesTheStateAndKeepsTheSharedServices() async throws {
        let defaults = TestDefaults("release-owner")
        defer { defaults.removeDomain() }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let survivor = process.makeWorkspaceState()
        weak var weakOwner: AppState?
        do {
            let closing = process.makeWorkspaceState()
            weakOwner = closing
            #expect(closing.environment.drafts === survivor.environment.drafts)
            #expect(closing.environment.promptArchive === survivor.environment.promptArchive)
            #expect(closing.environment.toolServices.mcp === survivor.environment.toolServices.mcp)
            #expect(closing.environment.toolServices.lsp === survivor.environment.toolServices.lsp)
            #expect(closing.environment.console.store === survivor.environment.console.store)
            #expect(closing.environment.turnPhases !== survivor.environment.turnPhases)
            #expect(closing.environment.approvals !== survivor.environment.approvals)
            #expect(closing.environment.events !== survivor.environment.events)
            process.workspaceDidAppear(closing, registry: AppWindowRegistry())
        }
        for _ in 0..<40 where weakOwner != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(weakOwner == nil)
        #expect(!survivor.environment.isBusyInAnotherWindow("bound"))
    }

    @Test func settingsPropagateWithoutMovingSelection() throws {
        let defaults = TestDefaults("shared-window-language")
        defer { defaults.removeDomain() }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        b.selectedSession = ChatSession(id: "other")
        let original = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = original }
        a.setLanguage(.russian)
        #expect(b.appLanguage == .russian)
        #expect(b.modelRoutingShortLabel().hasPrefix("Единая: "))
        b.setLanguage(.english)
        #expect(a.appLanguage == .english)
        #expect(a.modelRoutingShortLabel().hasPrefix("Single: "))
        #expect(b.selectedSession?.id == "other" && a.selectedSession == nil)
    }

    @Test func openingFolderDoesNotInheritAnotherChatOrOverwriteTheSharedName() throws {
        let defaults = TestDefaults("workspace-shared-names")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        a.selectedSession = ChatSession(id: "previous")
        let first = try #require(a.createNewProject(name: "Sample", path: path))
        #expect(a.selectedWorkspace?.name == "Sample")
        #expect(a.selectedSession == nil)
        #expect(b.workspaces.isEmpty)
        let opened = try #require(b.addWorkspace(path: path))
        #expect(opened.name == "Sample" && opened.id == first.id)
        #expect(bridge.loadProjects().map(\.name) == ["Sample"])
        #expect(a.selectedWorkspace?.id == first.id)
    }

    @Test func failedRegistrationAndRefreshRetainTheVisibleWorkspace() async throws {
        let defaults = TestDefaults("workspace-registry-failure")
        defer { defaults.removeDomain() }
        let bridge = DatabaseBridge(db: .createInMemory())
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: bridge)
        let a = process.makeWorkspaceState()
        let b = process.makeWorkspaceState()
        let root = FileManager.default.temporaryDirectory
        let project = root.appendingPathComponent("visible")
        let id = ProjectIdentityLogic.projectID(for: project.path)
        #expect(bridge.upsertProject(id: id, name: "visible", path: project.path))
        await a.loadProjectsFromDatabase()
        await b.loadProjectsFromDatabase()
        let selected: Workspace = try #require(a.workspaces.first)
        a.selectedWorkspace = selected
        try bridge.db.exec("PRAGMA query_only = ON")
        for action in ["project.open", "project.create"] {
            await #expect(throws: AppActionError.self) {
                _ = try await AppActionRouter.shared.perform(
                    action: action, params: ["path": root.path], appState: a)
            }
        }
        #expect(a.selectedWorkspace?.id == id && a.workspaces.map(\.id) == [id])
        #expect(a.shellActionNotice != nil)
        try bridge.db.exec("PRAGMA query_only = OFF")
        try bridge.db.exec("ALTER TABLE projects RENAME TO hidden_projects")
        await process.workspaceDidBecomeKey(b)?.value
        #expect(b.workspaces.map(\.id) == [id])
        try bridge.db.exec("ALTER TABLE hidden_projects RENAME TO projects")
        #expect(bridge.upsertProject(id: "next", name: "new", path: root.path))
        await process.workspaceDidBecomeKey(b)?.value
        #expect(Set(b.workspaces.map(\.id)) == [id, "next"])
        #expect(a.selectedWorkspace?.id == id)
    }

    @Test func closingDuringApprovalDeniesOnlyThatWindowsWaiter() async throws {
        _ = NSApplication.shared
        let defaults = TestDefaults("workspace-close-prompt")
        defer { defaults.removeDomain() }
        let process = MyCoderAppProcess(defaults: defaults, databaseBridge: DatabaseBridge(db: .createInMemory()))
        let registry = AppWindowRegistry()
        let first = mount(process, registry, x: -18000)
        let second = mount(process, registry, x: -19000)
        defer {
            if first.isVisible { first.close() }
            second.close()
        }
        let a = try await registeredOwner(first, registry)
        let b = try await registeredOwner(second, registry)
        let turn = a.beginGeneration(sessionID: "first", assistantID: "one")
        let other = b.beginGeneration(sessionID: "second", assistantID: "two")
        let approval = PendingToolApproval(callID: "call", tool: "read_file", message: "fixture")
        a.environment.approvals.register(approval, sessionID: "first", assistantID: "one")
        b.environment.approvals.register(approval, sessionID: "second", assistantID: "two")
        let wait = Task { await a.environment.approvals.awaitVerdict(id: approval.id) }
        await Task.yield()
        #expect(b.environment.isBusyInAnotherWindow("first"))
        first.close()
        #expect(!a.environment.turnPhases.isActive(turn))
        #expect(!b.environment.isBusyInAnotherWindow("first"))
        #expect(b.environment.turnPhases.isActive(other))
        #expect(b.environment.approvals.pendingCount(in: "second") == 1)
        #expect(a.environment.approvals.pendingCount(in: "first") == 0)
        a.environment.approvals.cancelPending(in: "first")
        #expect(await wait.value == false)
        b.environment.approvals.cancelPending(in: "second")
        b.endGeneration(other)
    }

    /// - Input: project identifier and its mounted state.
    /// - Output: a real project and stored chat selected by the UI entry points.
    /// - What: reads only the shared in-memory fixture, with automatic project indexing disabled.
    /// - Dependencies: AppState, DatabaseBridge.
    private func select(_ id: String, in state: AppState) async throws {
        state.updateSettings { $0.indexRepositories = false }
        await state.initializeDatabase()
        let workspace = try #require(state.workspaces.first { $0.id == id })
        state.selectWorkspace(workspace, reloadSessions: false)
        await state.loadSessionsFromDatabase(projectId: id, seedSidebarTree: true)
        let chat = try #require(state.sessions.first { $0.id == id + "-chat" })
        state.selectSession(chat)
    }

    /// - Input: production process, registry and offscreen x coordinate.
    /// - Output: a non-key, invisible native workspace fixture.
    /// - What: mounts the actual scene owner, visibility backing and registration lease.
    /// - Dependencies: NSHostingView, WorkspaceWindowHost.
    private func mount(_ process: MyCoderAppProcess, _ registry: AppWindowRegistry, x: CGFloat) -> NSWindow {
        let frame = NSRect(x: x, y: -18000, width: 150, height: 130)
        let window = WorkspaceFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: WorkspaceWindowHost(
            registry: registry, makeState: { process.makeWorkspaceState() }
        ) { state in
            Color.clear.onAppear { process.workspaceDidAppear(state, registry: registry) }
        })
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    /// - Input: mounted window and its registration table.
    /// - Output: a live full workspace owner, with bounded wait for AppKit.
    /// - What: fails if either production scene was downgraded to a read-only view.
    /// - Dependencies: WorkspaceSceneActionAdmissionRegistry.
    private func registeredOwner(_ window: NSWindow, _ registry: AppWindowRegistry) async throws -> AppState {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            window.contentView?.layoutSubtreeIfNeeded()
            if let state = registry.state(for: window),
               state.workspaceSceneActionAdmission.allowsPrimaryPresentation(for: window, state: state) {
                return state
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw TestFailure.noActiveWorkspace
    }

    private enum TestFailure: Error { case noActiveWorkspace }
}
