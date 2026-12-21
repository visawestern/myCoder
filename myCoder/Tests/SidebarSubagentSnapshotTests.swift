import Foundation
import Testing
@testable import MyCoderUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderTestSupport

@MainActor
@Suite("Sidebar sub-agent snapshots (3.2)")
struct SidebarSubagentSnapshotTests {
    @Test("A roots-only project list still loads its child disclosure on first mount")
    func rootsOnlySnapshotDoesNotSuppressFirstLoad() async {
        let database = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: TestDefaults("sidebar-child-mount"), databaseBridge: database)
        let project = Workspace(id: "first", name: "First", path: "/fixtures/sidebar-first")
        state.workspaces = [project]
        let parent = ChatSession(id: "parent", directory: project.path)
        let childID = addChild(database, parent: parent, at: project.path)
        state.updateSidebarSessions(projectID: project.id, sessions: [parent])

        state.loadSidebarSessions(for: project)
        let loaded = await waitForSidebar {
            projectChildIDs(state, project: project, parent: parent) == [childID]
        }
        #expect(loaded)
    }

    @Test("A tree for a shared directory does not suppress a second workspace's roots")
    func sharedPathStillLoadsEachWorkspace() async {
        let database = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: TestDefaults("sidebar-child-shared-directory"), databaseBridge: database)
        let path = "/fixtures/sidebar-shared"
        let first = Workspace(id: "first", name: "First", path: path)
        let alias = Workspace(id: "alias", name: "Alias", path: path)
        state.workspaces = [first, alias]
        let parent = ChatSession(id: "parent", directory: path)
        let childID = addChild(database, parent: parent, at: path)

        state.loadSidebarSessions(for: first)
        let firstLoaded = await waitForSidebar {
            projectChildIDs(state, project: first, parent: parent) == [childID]
        }
        #expect(firstLoaded)
        state.loadSidebarSessions(for: alias)
        let aliasLoaded = await waitForSidebar {
            projectChildIDs(state, project: alias, parent: parent) == [childID]
        }
        #expect(aliasLoaded)
    }

    @Test("A project refresh removes its last child and keeps other owners' disclosures")
    func emptyProjectReloadReplacesOnlyThatOwnersChildren() async {
        let database = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: TestDefaults("sidebar-child-project-refresh"), databaseBridge: database)
        let first = Workspace(id: "first", name: "First", path: "/fixtures/sidebar-first")
        let second = Workspace(id: "second", name: "Second", path: "/fixtures/sidebar-second")
        state.workspaces = [first, second]
        let firstParent = ChatSession(id: "first-parent", directory: first.path)
        let secondParent = ChatSession(id: "second-parent", directory: second.path)
        let localParent = ChatSession(id: "local-parent", directory: ChatSession.standaloneProjectKey)
        let firstChild = addChild(database, parent: firstParent, at: first.path)
        let secondChild = addChild(database, parent: secondParent, at: second.path)
        let localChild = addChild(database, parent: localParent, at: ChatSession.standaloneProjectKey)
        state.loadSidebarSessions(for: first)
        state.loadSidebarSessions(for: second)
        state.refreshSidebarProjectlessSessions()

        let initiallyLoaded = await waitForSidebar {
            projectChildIDs(state, project: first, parent: firstParent) == [firstChild]
                && projectChildIDs(state, project: second, parent: secondParent) == [secondChild]
                && standaloneChildIDs(state, parent: localParent) == [localChild]
        }
        #expect(initiallyLoaded)
        #expect(database.deleteSession(id: firstChild))
        state.loadSidebarSessions(for: first, force: true)
        let removed = await waitForSidebar {
            projectChildIDs(state, project: first, parent: firstParent)?.isEmpty == true
        }
        #expect(removed)
        #expect(projectChildIDs(state, project: second, parent: secondParent) == [secondChild])
        #expect(standaloneChildIDs(state, parent: localParent) == [localChild])
    }

    @Test("A standalone refresh also clears a deleted last child without dropping its parent")
    func emptyStandaloneReloadKeepsParent() {
        let database = DatabaseBridge(db: .createInMemory())
        let state = AppState(defaults: TestDefaults("sidebar-child-standalone-refresh"), databaseBridge: database)
        let parent = ChatSession(id: "local-parent", directory: ChatSession.standaloneProjectKey)
        let childID = addChild(database, parent: parent, at: ChatSession.standaloneProjectKey)
        state.refreshSidebarProjectlessSessions()
        #expect(standaloneChildIDs(state, parent: parent) == [childID])

        #expect(database.deleteSession(id: childID))
        state.refreshSidebarProjectlessSessions()
        #expect(standaloneChildIDs(state, parent: parent) == [])
    }

    private func addChild(_ bridge: DatabaseBridge, parent: ChatSession, at projectKey: String) -> String {
        bridge.createSession(id: parent.id, projectId: projectKey, title: parent.title, directory: parent.directory)
        return bridge.createSubagentSession(
            parentSessionID: parent.id, projectKey: projectKey, directory: parent.directory, title: "Child"
        ).id
    }

    private func projectChildIDs(_ state: AppState, project: Workspace, parent: ChatSession) -> [String]? {
        for item in state.sidebarTreeItems {
            if case .project(let node) = item, node.id == project.id, node.sessions.contains(where: { $0.id == parent.id }) {
                return node.childrenByParentID[parent.id]?.map(\.id) ?? []
            }
        }
        return nil
    }

    private func standaloneChildIDs(_ state: AppState, parent: ChatSession) -> [String]? {
        for item in state.sidebarTreeItems {
            if case .projectlessChat(let node) = item, node.id == parent.id {
                return node.children.map(\.id)
            }
        }
        return nil
    }

    private func waitForSidebar(_ ready: @MainActor () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while !ready(), clock.now < deadline {
            await Task.yield()
        }
        return ready()
    }
}
