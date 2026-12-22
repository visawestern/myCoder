import Foundation
import Observation
import Testing
@testable import myCoder
import MyCoderTestSupport

@MainActor
@Suite("Local workspace loads do not overwrite a reentrant selection")
struct AppStateWorkspaceLoadPresentationTests {
    enum VisitChange: CaseIterable, Sendable {
        case relink
        case returnToSameProject
    }

    @Test("A feed observer can replace the visit before the sidebar and tasks are updated",
          arguments: VisitChange.allCases)
    func reentrantSelectionKeepsItsOwnProjection(change: VisitChange) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("load-\(UUID())")
        let originalPath = scratch.appendingPathComponent("original").path
        let nextPath = change == .relink ? scratch.appendingPathComponent("relinked").path : originalPath
        let ownerID = "fixture-project"
        let start = Workspace(id: ownerID, name: "Original", path: originalPath)
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch)
        bridge.createSession(id: "disk-project", projectId: originalPath, title: "Disk project", directory: originalPath)
        bridge.createSession(id: "disk-standalone", projectId: ChatSession.standaloneProjectKey,
                             title: "Disk standalone", directory: ChatSession.standaloneProjectKey)
        let state = AppState(defaults: TestDefaults(#function), databaseBridge: bridge)
        state.updateSettings { $0.indexRepositories = false }
        state.workspaces = [start]
        state.selectedWorkspace = start
        let priorVisit = state.tabs.workspaceSelectionGeneration
        withObservationTracking {
            _ = state.sessions
        } onChange: {
            MainActor.assumeIsolated {
                // Even a return to the same path starts a new visit.
                let next = Workspace(id: ownerID, name: "Current", path: nextPath,
                                     tasks: [WorkspaceTask(id: "current-task", title: "Current task")])
                if change == .returnToSameProject { state.selectedWorkspace = nil }
                state.selectedWorkspace = next
                state.workspaces = [next]
                let chat = ChatSession(id: "current-chat", title: "Current chat", directory: nextPath)
                state.sessions = [chat]
                state.updateSidebarSessions(projectID: ownerID, sessions: [chat])
                state.updateSidebarProjectlessSessions([
                    ChatSession(id: "current-standalone", directory: ChatSession.standaloneProjectKey)
                ])
            }
        }

        await state.loadSessionsFromDatabase(projectId: ownerID, selectionGeneration: priorVisit)

        #expect(state.tabs.workspaceSelectionGeneration != priorVisit)
        #expect(state.selectedWorkspace?.path == nextPath)
        #expect(state.sessions.map(\.id) == ["current-chat"])
        #expect(state.sidebarProjectSessions[ownerID]?.map(\.id) == ["current-chat"])
        #expect(state.sidebarProjectlessSessions.map(\.id) == ["current-standalone"])
        #expect(state.workspaces.first?.tasks.map(\.id) == ["current-task"])
    }

    @Test("Without a new visit, all projections show the real stored rows")
    func matchingVisitKeepsNormalRefresh() async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("load-\(UUID())")
        let workspace = Workspace(id: "fixture-project", name: "Fixture", path: scratch.path)
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: scratch)
        bridge.createSession(id: "stored", projectId: workspace.path, title: "Stored", directory: workspace.path)
        bridge.createSession(id: "solo", projectId: ChatSession.standaloneProjectKey,
                             title: "Solo", directory: ChatSession.standaloneProjectKey)
        let state = AppState(defaults: TestDefaults(#function), databaseBridge: bridge)
        state.updateSettings { $0.indexRepositories = false }
        state.workspaces = [workspace]
        state.selectedWorkspace = workspace

        await state.loadSessionsFromDatabase(projectId: workspace.id)

        #expect(state.sessions.map(\.id) == ["stored", "solo"])
        #expect(state.sidebarProjectSessions[workspace.id]?.map(\.id) == ["stored"])
        #expect(state.sidebarProjectlessSessions.map(\.id) == ["solo"])
        #expect(state.workspaces.first?.tasks.map(\.id) == ["stored"])
    }
}
