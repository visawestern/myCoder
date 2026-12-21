import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
@testable import MyCoderUI

@MainActor
@Suite("Project tasks belong to the title bar's window")
struct WindowProjectTasksOwnershipTests {
    @Test("Same path and chat ID do not borrow another window's task-board draft")
    func opensOnlyTheOwningStore() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("window-project-tasks-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = try setupProject(in: root)
        let homeA = root.appendingPathComponent("a-home")
        let homeB = root.appendingPathComponent("b-home")
        let a = makeWindow(workspace, home: homeA)
        let b = makeWindow(workspace, home: homeB)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: workspace.path, homeDirectory: homeA)
            ProjectDatabaseManager.evictProject(projectPath: workspace.path, homeDirectory: homeB)
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove isolated project tasks fixture: \(error)")
            }
        }

        try #require(a.databaseBridge.saveSpecWizardDraft(
            SpecWizardDraft(status: .complete, goal: "Only A"), projectPath: workspace.path))
        let connectionA = try #require(a.databaseBridge.resolveProjectDatabase(for: workspace.path))
        let connectionB = try #require(b.databaseBridge.resolveProjectDatabase(for: workspace.path))
        #expect(connectionA.databaseFileURL != connectionB.databaseFileURL)
        #expect(a.selectedSessionID == "same-chat" && b.selectedSessionID == "same-chat")

        #expect(a.canOpenProjectTasks(for: workspace))
        #expect(!b.canOpenProjectTasks(for: workspace))
        #expect(!b.openProjectTasks(for: workspace))
        #expect(b.activeSpecWizardProjectPath == nil)
        #expect(b.databaseBridge.loadSpecWizardDraft(projectPath: workspace.path) == nil)
        #expect(a.openProjectTasks(for: workspace))
        #expect(a.presentedSpecWizardPath == workspace.path)
        #expect(a.specWizardHostSessionID == "same-chat")
        let boardA = try a.uiServices.specWizard.session(
            projectPath: workspace.path, projectName: workspace.name, appState: a)
        #expect(boardA.draft.goal == "Only A")

        try #require(b.databaseBridge.saveSpecWizardDraft(
            SpecWizardDraft(status: .forced, goal: "Only B"), projectPath: workspace.path))
        #expect(b.canOpenProjectTasks(for: workspace))
        #expect(b.openProjectTasks(for: workspace))
        let boardB = try b.uiServices.specWizard.session(
            projectPath: workspace.path, projectName: workspace.name, appState: b)
        #expect(boardB.draft.goal == "Only B")
        #expect(boardA !== boardB && boardA.draft.goal == "Only A")
        b.activeSpecWizardProjectPath = nil
        b.specWizardHostSessionID = nil
        try #require(b.databaseBridge.clearSpecWizardDraft(projectPath: workspace.path))
        #expect(!b.openProjectTasks(for: workspace))
        #expect(b.activeSpecWizardProjectPath == nil)
        #expect(a.databaseBridge.loadSpecWizardDraft(projectPath: workspace.path)?.goal == "Only A")
        #expect(a.presentedSpecWizardPath == workspace.path)
    }

    @Test("Without an explicit home, the availability and board use the same isolated default")
    func defaultStoreIsSharedByButtonAndBoard() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("window-tasks-default-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let workspace = try setupProject(in: root)
        let testHome = ProjectDatabaseManager.defaultHomeDirectory
        let state = makeWindow(workspace, home: nil)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: workspace.path, homeDirectory: testHome)
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove isolated default-store fixture: \(error)")
            }
        }

        // In test mode even the legacy real-home argument maps to a scratch file.
        try #require(TestRunDetector.isRunningTests)
        try #require(testHome != FileManager.default.homeDirectoryForCurrentUser)
        let connection = try #require(state.databaseBridge.resolveProjectDatabase(for: workspace.path))
        let expectedFile = ProjectDatabaseManager.currentDatabaseURL(homeDirectory: testHome)
        #expect(connection.databaseFileURL == expectedFile)
        #expect(!state.canOpenProjectTasks(for: workspace))
        try #require(state.databaseBridge.saveSpecWizardDraft(
            SpecWizardDraft(status: .complete, goal: "Isolated default"), projectPath: workspace.path))
        #expect(state.canOpenProjectTasks(for: workspace))
        #expect(state.openProjectTasks(for: workspace))
        let board = try state.uiServices.specWizard.session(
            projectPath: workspace.path, projectName: workspace.name, appState: state)
        #expect(board.draft.goal == "Isolated default")
    }

    @Test("A stale title bar cannot open the prior project after same-ID relink")
    func staleProjectSnapshotIsRejected() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("window-tasks-stale-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let old = try setupProject(in: root)
        let home = root.appendingPathComponent("home")
        let state = makeWindow(old, home: home)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: old.path, homeDirectory: home)
            do {
                try FileManager.default.removeItem(at: root)
            } catch {
                Issue.record("Could not remove isolated stale-titlebar fixture: \(error)")
            }
        }
        try #require(state.databaseBridge.saveSpecWizardDraft(SpecWizardDraft(), projectPath: old.path))
        #expect(state.canOpenProjectTasks(for: old))
        let relinked = Workspace(id: old.id, name: old.name, path: root.appendingPathComponent("new-path").path)
        state.selectedWorkspace = relinked
        #expect(!state.canOpenProjectTasks(for: old))
        #expect(!state.openProjectTasks(for: old))
        #expect(state.activeSpecWizardProjectPath == nil)
    }

    @Test("The board reports the original project open error")
    func boardPreservesProjectOpenError() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("missing-tasks-\(UUID())")
        let missing = ChatSession.normalizedPath(root.appendingPathComponent("project").path)
        let workspace = Workspace(id: "missing-project", name: "Missing", path: missing)
        let state = makeWindow(workspace, home: root.appendingPathComponent("home"))
        #expect(!state.canOpenProjectTasks(for: workspace))
        #expect(throws: ProjectDatabaseError.projectDirectoryNotFound(missing)) {
            try state.uiServices.specWizard.session(
                projectPath: missing, projectName: workspace.name, appState: state)
        }
    }

    /// - Input: a bounded private fixture.
    /// - Output: a workspace with a real project directory.
    /// - What: gives both stores the exact same canonical project key.
    /// - Dependencies: FileManager, ChatSession.normalizedPath.
    private func setupProject(in root: URL) throws -> Workspace {
        let project = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        return Workspace(id: "same-project", name: "Fixture", path: ChatSession.normalizedPath(project.path))
    }

    /// - Input: the shared fixture project and the window's own SQLite root.
    /// - Output: a selected chat with the same ID as the other window.
    /// - What: injects the store instead of mutating the program's shared database.
    /// - Dependencies: AppState, DatabaseBridge.
    private func makeWindow(_ workspace: Workspace, home: URL?) -> AppState {
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        let state = AppState(defaults: TestDefaults("window-tasks"), databaseBridge: bridge)
        let chat = ChatSession(id: "same-chat", directory: workspace.path)
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace
        state.sessions = [chat]
        state.selectedSession = chat
        return state
    }
}
