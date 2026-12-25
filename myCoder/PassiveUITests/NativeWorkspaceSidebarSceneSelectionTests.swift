import AppKit
import Foundation
import Observation
import SwiftUI
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderUI

@MainActor
fileprivate final class SidebarSelectionButtonReceipt {
    var actions: [SidebarSelectionButtonKey: PrimitiveButtonStyleConfiguration] = [:]
    var displayedProjectID: String?
    var displayedChatID: String?
}

fileprivate struct SidebarSelectionButtonKey: Hashable {
    let row: String
    let visitID: UUID?
    let nativeID: UUID?
    let refreshID: UUID?
}

/// A synthetic data-source update redraws the actual sidebar controls while
/// retaining their native scene, just as a refreshed project tree can.
@MainActor
@Observable
fileprivate final class SidebarSelectionRefresh {
    var id = UUID()
}

@MainActor
fileprivate func sidebarSelectionKey(_ row: String, _ selection: WorkspaceSidebarLocalSelection,
                                     refresh: SidebarSelectionRefresh? = nil) -> SidebarSelectionButtonKey {
    sidebarSelectionKey(row, selection, refreshID: refresh?.id)
}

@MainActor
fileprivate func sidebarSelectionKey(_ row: String, _ selection: WorkspaceSidebarLocalSelection,
                                     refreshID: UUID?) -> SidebarSelectionButtonKey {
    .init(row: row, visitID: selection.holder.selection?.visitID,
          nativeID: selection.panel.livePresentationID, refreshID: refreshID)
}

fileprivate struct SidebarSelectionCaptureStyle: PrimitiveButtonStyle {
    let key: SidebarSelectionButtonKey
    let receipt: SidebarSelectionButtonReceipt
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onAppear { receipt.actions[key] = configuration }
    }
}

/// The actual sidebar Button and local selection adapter, with the same native
/// panel receipt as a workspace host. Explicit synthetic rows and one DB;
/// no AppState, active action, profile, command or provider.
fileprivate struct SidebarSelectionSurface: View {
    let selection: WorkspaceSidebarLocalSelection
    let projects: [Workspace]
    let chats: [ChatSession]
    let receipt: SidebarSelectionButtonReceipt
    var refresh: SidebarSelectionRefresh? = nil

    var body: some View {
        let scope = selection.displayed.scope
        let renderRevision = refresh?.id
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                let chat = chats[index]
                let projectKey = sidebarSelectionKey("project-\(index)", selection, refreshID: renderRevision)
                let chatKey = sidebarSelectionKey("chat-\(index)", selection, refreshID: renderRevision)
                WorkspaceSidebarSelectionButton(selection: selection.workspaceAction(project)) {
                    Text(project.name).fontWeight(selection.isWorkspaceSelected(project) ? .semibold : .regular)
                }
                .buttonStyle(SidebarSelectionCaptureStyle(key: projectKey, receipt: receipt))
                .id(projectKey)
                WorkspaceSidebarSelectionButton(selection: selection.chatAction(chat, workspace: project)) {
                    Text(chat.title).fontWeight(selection.isChatSelected(chat, workspace: project) ? .semibold : .regular)
                }
                .buttonStyle(SidebarSelectionCaptureStyle(key: chatKey, receipt: receipt))
                .id(chatKey)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(WorkspacePanelVisibilityWindowAttachment(owner: selection.panel).frame(width: 0, height: 0))
        .onAppear {
            receipt.displayedProjectID = scope.projectID
            receipt.displayedChatID = scope.chatID
        }
        .onChange(of: scope) { _, value in
            receipt.displayedProjectID = value.projectID
            receipt.displayedChatID = value.chatID
        }
    }
}

fileprivate final class SidebarSelectionFixtureWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
@Suite("Mounted independent sidebar selection controls", .serialized, .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MYCODER_QA_PASSIVE_SIDEBAR"] == "1"
                    && ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"))
struct NativeWorkspaceSidebarSceneSelectionTests {
    @Test("Actual sidebar buttons reject stale local visits, retained native reopen, and closed windows")
    func independentSidebarButtons() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let projects = [
            Workspace(id: "fixture-a", name: "Fixture A", path: "/synthetic/sidebar/a"),
            Workspace(id: "fixture-b", name: "Fixture B", path: "/synthetic/sidebar/b")
        ]
        let chats = [
            ChatSession(id: "chat-a", title: "Chat A", directory: projects[0].path),
            ChatSession(id: "chat-b", title: "Chat B", directory: projects[1].path)
        ]
        for (project, chat) in zip(projects, chats) {
            try db.insertProject(id: project.id, name: project.name, path: project.path)
            try db.insertSession(id: chat.id, projectId: project.id, title: chat.title, directory: chat.directory)
        }
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/sidebar"))
        let backend = WorkspaceSceneSelectionSnapshot(scope: .init(projectID: projects[0].id,
            projectPath: projects[0].path, chatID: chats[0].id, chatDirectory: chats[0].directory),
            projectTitle: projects[0].name, chatTitle: chats[0].title)
        let a = owner(bridge: bridge, backend: backend)
        let b = owner(bridge: bridge, backend: backend)
        let receiptA = SidebarSelectionButtonReceipt(), receiptB = SidebarSelectionButtonReceipt()
        let first = mount(SidebarSelectionSurface(selection: a, projects: projects, chats: chats, receipt: receiptA), offset: 0)
        let second = mount(SidebarSelectionSurface(selection: b, projects: projects, chats: chats, receipt: receiptB), offset: 440)
        defer { close(first); close(second) }
        try await wait([first, second]) {
            a.panel.livePresentationID != nil && b.panel.livePresentationID != nil
                && receiptA.actions[sidebarSelectionKey("chat-1", a)] != nil
                && receiptB.actions[sidebarSelectionKey("project-0", b)] != nil
                && receiptB.actions[sidebarSelectionKey("chat-0", b)] != nil
                && receiptB.actions[sidebarSelectionKey("chat-1", b)] != nil
                && receiptA.displayedChatID == chats[0].id && receiptB.displayedChatID == chats[0].id
        }
        let oldB = try #require(b.holder.selection)
        let oldProjectA = try #require(receiptB.actions[sidebarSelectionKey("project-0", b)])
        let oldChatA = try #require(receiptB.actions[sidebarSelectionKey("chat-0", b)])
        let oldChatB = try #require(receiptB.actions[sidebarSelectionKey("chat-1", b)])
        oldChatB.trigger()
        try await wait([first, second]) {
            receiptA.displayedChatID == chats[0].id && receiptB.displayedChatID == chats[1].id
                && receiptB.displayedProjectID == projects[1].id
                && receiptB.actions[sidebarSelectionKey("project-0", b)] != nil
                && receiptB.actions[sidebarSelectionKey("project-1", b)] != nil
        }
        #expect(a.isChatSelected(chats[0], workspace: projects[0]))
        #expect(b.isChatSelected(chats[1], workspace: projects[1]))
        #expect(!b.isChatSelected(chats[0], workspace: projects[0]))
        #expect(a.backend.scope == backend.scope && b.backend.scope == backend.scope)
        let selectedB = try #require(b.holder.selection)
        oldProjectA.trigger()
        #expect(b.holder.isCurrent(selectedB, sceneID: b.sceneID, bridge: bridge))
        let projectB = try #require(receiptB.actions[sidebarSelectionKey("project-1", b)])
        projectB.trigger()
        #expect(b.holder.isCurrent(selectedB, sceneID: b.sceneID, bridge: bridge))
        #expect(b.isChatSelected(chats[1], workspace: projects[1]))
 
        let projectA = try #require(receiptB.actions[sidebarSelectionKey("project-0", b)])
        projectA.trigger()
        try await wait([first, second]) {
            receiptB.displayedProjectID == projects[0].id && receiptB.displayedChatID == nil
                && receiptB.actions[sidebarSelectionKey("chat-0", b)] != nil
        }
        oldChatA.trigger()
        #expect(b.displayed.scope.chatID == nil)
        let buttonA = try #require(receiptB.actions[sidebarSelectionKey("chat-0", b)])
        buttonA.trigger()
        try await wait([first, second]) {
            receiptB.displayedChatID == chats[0].id
                && receiptB.actions[sidebarSelectionKey("chat-1", b)] != nil
        }
        #expect(!b.holder.isCurrent(oldB, sceneID: b.sceneID, bridge: bridge))
        #expect(!b.holder.isCurrent(selectedB, sceneID: b.sceneID, bridge: bridge))
        let returnedB = try #require(b.holder.selection)
        oldChatB.trigger() // exact A→B→A scope does not revive its old button
        #expect(b.holder.isCurrent(returnedB, sceneID: b.sceneID, bridge: bridge))

        let oldFirstButton = try #require(receiptA.actions[sidebarSelectionKey("chat-1", a)])
        let oldNative = try #require(a.panel.livePresentationID)
        first.orderOut(nil)
        try await wait([second]) { a.panel.livePresentationID == nil }
        first.orderBack(nil)
        try await wait([first, second]) {
            a.panel.livePresentationID != nil && a.panel.livePresentationID != oldNative
                && receiptA.actions[sidebarSelectionKey("chat-1", a)] != nil
        }
        oldFirstButton.trigger() // same retained scene and chat after its native reopen
        #expect(a.isChatSelected(chats[0], workspace: projects[0]))
        let freshFirstButton = try #require(receiptA.actions[sidebarSelectionKey("chat-1", a)])
        freshFirstButton.trigger()
        try await wait([first, second]) {
            receiptA.displayedChatID == chats[1].id
                && receiptA.actions[sidebarSelectionKey("chat-0", a)] != nil
        }
        #expect(b.isChatSelected(chats[0], workspace: projects[0]))
        let beforeCloseButton = try #require(receiptA.actions[sidebarSelectionKey("chat-0", a)])
        let firstBeforeClose = a.displayed.scope
        close(first)
        try await wait([second]) { a.panel.livePresentationID == nil && b.panel.livePresentationID != nil }
        beforeCloseButton.trigger()
        #expect(a.displayed.scope == firstBeforeClose && b.isChatSelected(chats[0], workspace: projects[0]))
        #expect(try db.countMessages(sessionId: chats[0].id) == 0)
        #expect(try db.countMessages(sessionId: chats[1].id) == 0)
    }

    @Test("A newly rendered explicit row recovers local selection after a prepared database generation changes")
    func newGenerationRequiresNewExplicitRow() async throws {
        try #require(TestRunDetector.isRunningTests)
        _ = NSApplication.shared
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let projects = [
            Workspace(id: "reset-a", name: "Fixture A", path: "/synthetic/reset/a"),
            Workspace(id: "reset-b", name: "Fixture B", path: "/synthetic/reset/b")
        ]
        let chats = [
            ChatSession(id: "reset-chat-a", title: "Chat A", directory: projects[0].path),
            ChatSession(id: "reset-chat-b", title: "Chat B", directory: projects[1].path)
        ]
        try seedResetFixture(db, projects: projects, chats: chats, prefix: "old")
        let firstGeneration = try #require(db.startupReadReceipt)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: "/synthetic/reset"))
        let backend = WorkspaceSceneSelectionSnapshot(workspace: projects[0], session: chats[0])
        let a = owner(bridge: bridge, backend: backend), b = owner(bridge: bridge, backend: backend)
        let receiptA = SidebarSelectionButtonReceipt(), receiptB = SidebarSelectionButtonReceipt()
        let refreshA = SidebarSelectionRefresh(), refreshB = SidebarSelectionRefresh()
        let first = mount(SidebarSelectionSurface(selection: a, projects: projects, chats: chats,
                                                 receipt: receiptA, refresh: refreshA), offset: 0)
        let second = mount(SidebarSelectionSurface(selection: b, projects: projects, chats: chats,
                                                  receipt: receiptB, refresh: refreshB), offset: 440)
        defer { close(first); close(second) }
        try await wait([first, second]) {
            a.panel.livePresentationID != nil && b.panel.livePresentationID != nil
                && receiptA.actions[sidebarSelectionKey("chat-1", a, refresh: refreshA)] != nil
                && receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)] != nil
        }
        let firstNative = try #require(a.panel.livePresentationID)
        let secondNative = try #require(b.panel.livePresentationID)
        let oldA = try #require(a.holder.selection), oldB = try #require(b.holder.selection)
        #expect(a.holder.allowsActiveBackend(backend: backend, sceneID: a.sceneID, bridge: bridge, isPrimary: false))
        #expect(b.holder.allowsActiveBackend(backend: backend, sceneID: b.sceneID, bridge: bridge, isPrimary: false))
        // The original immediate model method cannot bypass the same stale recovery denial.
        let immediate = WorkspaceSceneSelectionPresentation(ownerID: UUID(), bridge: bridge, initial: backend)
        let oldButton = try #require(receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)])

        // Reprepare only this explicitly in-memory SQLite. The unavailable
        // interval must not grant the next generation to any captured button.
        db.disconnectForReset()
        #expect(db.startupReadReceipt == nil && db.db == nil)
        refreshA.id = UUID(); refreshB.id = UUID()
        try await wait([first, second]) {
            receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)] != nil
        }
        let unavailable = try #require(receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)])
        db.reopenAfterReset()
        try seedResetFixture(db, projects: projects, chats: chats, prefix: "new")
        let generation = try #require(db.startupReadReceipt)
        try #require(generation != firstGeneration)
        // The ordinary observer must still not silently renew an old selected chat.
        a.holder.observeBackend(backend, sceneID: a.sceneID, bridge: bridge, isPrimary: false)
        b.holder.observeBackend(backend, sceneID: b.sceneID, bridge: bridge, isPrimary: false)
        #expect(a.holder.selection == oldA && b.holder.selection == oldB)
        #expect(!a.holder.isCurrent(oldA, sceneID: a.sceneID, bridge: bridge))
        #expect(!b.holder.isCurrent(oldB, sceneID: b.sceneID, bridge: bridge))
        #expect(b.holder.visualScope(for: oldB, sceneID: b.sceneID, bridge: bridge) == nil)
        #expect(!b.holder.allowsActiveBackend(backend: backend, sceneID: b.sceneID, bridge: bridge, isPrimary: false))
        #expect(immediate.selectLocal(backend, sceneID: immediate.ownerID, bridge: bridge, isPrimary: false))
        #expect(immediate.selection?.databaseGeneration == generation)
        #expect(!immediate.allowsActiveBackend(backend: backend, sceneID: immediate.ownerID, bridge: bridge, isPrimary: false))

        refreshA.id = UUID(); refreshB.id = UUID()
        try await wait([first, second]) {
            receiptA.actions[sidebarSelectionKey("chat-1", a, refresh: refreshA)] != nil
                && receiptB.actions[sidebarSelectionKey("project-0", b, refresh: refreshB)] != nil
                && receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)] != nil
        }
        try #require(a.panel.livePresentationID == firstNative && b.panel.livePresentationID == secondNative)
        oldButton.trigger()
        unavailable.trigger()
        #expect(b.holder.selection == oldB)
        let freshProject = try #require(receiptB.actions[sidebarSelectionKey("project-0", b, refresh: refreshB)])
        let beforeProject = try #require(receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)])
        freshProject.trigger() // Same project must clear its old-generation chat.
        try await wait([first, second]) {
            receiptB.displayedProjectID == projects[0].id && receiptB.displayedChatID == nil
                && receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)] != nil
        }
        let projectOnly = try #require(b.holder.selection)
        #expect(projectOnly.databaseGeneration == generation && projectOnly.visitID != oldB.visitID)
        #expect(b.holder.visualScope(for: projectOnly, sceneID: b.sceneID, bridge: bridge) == nil)
        #expect(a.holder.selection == oldA)
        beforeProject.trigger()
        #expect(b.holder.selection == projectOnly)
        let freshChat = try #require(receiptB.actions[sidebarSelectionKey("chat-1", b, refresh: refreshB)])
        freshChat.trigger()
        try await wait([first, second]) { receiptB.displayedChatID == chats[1].id }
        let selected = try #require(b.holder.selection)
        try #require(selected.databaseGeneration == generation && selected.visitID != oldB.visitID)
        #expect(b.holder.isCurrent(selected, sceneID: b.sceneID, bridge: bridge))
        let messagesB = try readResetMessages(b, selected: selected)
        #expect(messagesB == ["new-reset-chat-b"])
        #expect(!b.holder.allowsActiveBackend(backend: backend, sceneID: b.sceneID, bridge: bridge, isPrimary: false))
        #expect(a.holder.selection == oldA)

        // A fresh explicit same-chat row can recover the saved read directly.
        // Exact agreement with the shared backend still does not prove that
        // its operational generation was refreshed.
        let directFreshChat = try #require(receiptA.actions[sidebarSelectionKey("chat-0", a, refresh: refreshA)])
        directFreshChat.trigger()
        try await wait([first, second]) {
            a.holder.selection?.databaseGeneration == generation
                && receiptA.actions[sidebarSelectionKey("chat-1", a, refresh: refreshA)] != nil
        }
        let recoveredA = try #require(a.holder.selection)
        #expect(recoveredA.snapshot.scope == backend.scope && recoveredA.visitID != oldA.visitID)
        #expect(a.holder.isCurrent(recoveredA, sceneID: a.sceneID, bridge: bridge))
        let messagesA = try readResetMessages(a, selected: recoveredA)
        #expect(messagesA == ["new-reset-chat-a"])
        #expect(!a.holder.allowsActiveBackend(backend: backend, sceneID: a.sceneID, bridge: bridge, isPrimary: false))

        let otherChat = try #require(receiptA.actions[sidebarSelectionKey("chat-1", a, refresh: refreshA)])
        otherChat.trigger()
        try await wait([first, second]) {
            receiptA.displayedChatID == chats[1].id
                && receiptA.actions[sidebarSelectionKey("chat-0", a, refresh: refreshA)] != nil
        }
        let returnChat = try #require(receiptA.actions[sidebarSelectionKey("chat-0", a, refresh: refreshA)])
        returnChat.trigger()
        try await wait([first, second]) { receiptA.displayedChatID == chats[0].id }
        let returnedA = try #require(a.holder.selection)
        #expect(returnedA.visitID != recoveredA.visitID && returnedA.snapshot.scope == backend.scope)
        #expect(!a.holder.isCurrent(recoveredA, sceneID: a.sceneID, bridge: bridge))
        let renamed = WorkspaceSceneSelectionSnapshot(scope: backend.scope, projectTitle: backend.projectTitle,
                                                      chatTitle: "Renamed synthetic label")
        a.holder.observeBackend(renamed, sceneID: a.sceneID, bridge: bridge, isPrimary: false)
        #expect(a.holder.selection?.snapshot.chatTitle == renamed.chatTitle)
        #expect(a.holder.isCurrent(returnedA, sceneID: a.sceneID, bridge: bridge))
        #expect(!a.holder.allowsActiveBackend(backend: renamed, sceneID: a.sceneID, bridge: bridge, isPrimary: false))
        first.orderOut(nil)
        try await wait([second]) { a.panel.livePresentationID == nil }
        first.orderBack(nil)
        try await wait([first, second]) { a.panel.livePresentationID != nil && a.panel.livePresentationID != firstNative }
        #expect(!a.holder.allowsActiveBackend(backend: renamed, sceneID: a.sceneID, bridge: bridge, isPrimary: false))
        let returnedMessages = try readResetMessages(a, selected: returnedA)
        #expect(returnedMessages == ["new-reset-chat-a"])
        #expect(b.holder.selection == selected)
        #expect(a.backend.scope == backend.scope && b.backend.scope == backend.scope)
        #expect(try db.countMessages(sessionId: chats[0].id) == 1)
        #expect(try db.countMessages(sessionId: chats[1].id) == 1)
    }

    private func readResetMessages(_ local: WorkspaceSidebarLocalSelection,
                                   selected: WorkspaceSceneSelectionPresentation.Selection) throws -> [String] {
        let scope = try #require(local.holder.visualScope(for: selected, sceneID: local.sceneID, bridge: local.bridge))
        let source = PassiveVisualHistorySource(sceneID: local.panel.ownerID, bridge: local.bridge)
        let readOpening = try source.open(scope: scope)
        let opening = try #require(readOpening)
        let readPage = try source.readPage(opening: opening, currentScope: scope, direction: .older)
        let page = try #require(readPage)
        return page.rows.map(\.messageID)
    }

    private func seedResetFixture(_ db: DatabaseManager, projects: [Workspace], chats: [ChatSession],
                                  prefix: String) throws {
        for (project, chat) in zip(projects, chats) {
            try db.insertProject(id: project.id, name: project.name, path: project.path)
            try db.insertSession(id: chat.id, projectId: project.id, title: chat.title, directory: chat.directory)
            try db.insertMessage(id: "\(prefix)-\(chat.id)", sessionId: chat.id, role: "user", content: "Fixture \(prefix)")
        }
    }

    private func owner(bridge: DatabaseBridge, backend: WorkspaceSceneSelectionSnapshot) -> WorkspaceSidebarLocalSelection {
        let id = UUID()
        let panel = WorkspacePanelVisibilityPresentation(ownerID: id)
        let holder = WorkspaceSceneSelectionPresentation(ownerID: id, bridge: bridge, initial: backend)
        return .init(holder: holder, panel: panel, sceneID: id, bridge: bridge, backend: backend)
    }

    private func mount<V: View>(_ content: V, offset: CGFloat) -> NSWindow {
        let frame = NSRect(x: -20_000 - offset, y: -20_000, width: 400, height: 280)
        let window = SidebarSelectionFixtureWindow(contentRect: frame, styleMask: [.borderless],
                                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.isExcludedFromWindowsMenu = true
        window.ignoresMouseEvents = true
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: frame.size)
        window.contentView = host
        window.setFrameOrigin(frame.origin)
        window.orderBack(nil)
        return window
    }

    private func close(_ window: NSWindow) {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    private func wait(_ windows: [NSWindow], until predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        repeat {
            for window in windows {
                window.contentView?.layoutSubtreeIfNeeded()
                window.displayIfNeeded()
            }
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(12))
        } while ContinuousClock.now < deadline
        try #require(predicate())
    }
}
