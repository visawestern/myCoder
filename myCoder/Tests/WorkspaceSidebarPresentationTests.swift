import Observation
import Synchronization
import SwiftUI
import Testing
import MyCoderUI

@MainActor
@Suite("Workspace sidebar presentation belongs to the window")
struct WorkspaceSidebarPresentationTests {
    @Test("Different filter and sort controls project the same data independently")
    func independentProjectLists() {
        let first = WorkspaceSidebarPresentation()
        let second = WorkspaceSidebarPresentation()
        let projects = [
            Workspace(id: "one", name: "Aurora", path: "/fictional/a"),
            Workspace(id: "two", name: "Aurora Lab", path: "/fictional/b"),
            Workspace(id: "three", name: "Borealis", path: "/fictional/c")
        ]
        let sessions = [ChatSession(id: "shared", directory: "/fictional/a")]

        first.toggleSearch()
        first.workspaceFilterQuery = " aurora "
        first.workspaceFilterPreset = .hasSessions
        first.workspaceSortOrder = .nameAsc
        second.workspaceSortOrder = .nameDesc

        #expect(first.projects(from: projects, knownSessions: sessions).map(\.id) == ["one"])
        #expect(second.projects(from: projects, knownSessions: sessions).map(\.id) == ["three", "two", "one"])

        first.toggleSearch()
        #expect(!first.showWorkspaceSearchField)
        #expect(first.workspaceFilterQuery.isEmpty)
        #expect(first.workspaceFilterPreset == .hasSessions)
        #expect(second.projects(from: projects, knownSessions: sessions).map(\.id) == ["three", "two", "one"])
    }

    @Test("Opening and dismissing the workspace overview belongs to one scene")
    func overviewVisibilityIsIndependent() {
        @Bindable var first = WorkspaceSidebarPresentation()
        @Bindable var second = WorkspaceSidebarPresentation()
        let secondInvalidations = Mutex(0)
        withObservationTracking {
            _ = second.showWorkspacesOverview
        } onChange: {
            secondInvalidations.withLock { $0 += 1 }
        }

        // The real header uses this local handler; dismissal of the real
        // sheet writes the same local property through its SwiftUI binding.
        first.openWorkspacesOverview()
        #expect(first.showWorkspacesOverview)
        #expect(!second.showWorkspacesOverview)
        #expect(secondInvalidations.withLock { $0 } == 0)

        second.openWorkspacesOverview()
        #expect(second.showWorkspacesOverview)
        #expect(secondInvalidations.withLock { $0 } == 1)

        let firstSheet = $first.showWorkspacesOverview
        firstSheet.wrappedValue = false
        #expect(!first.showWorkspacesOverview)
        #expect(second.showWorkspacesOverview)

        let secondSheet = $second.showWorkspacesOverview
        secondSheet.wrappedValue = false
        first.openWorkspacesOverview()
        #expect(first.showWorkspacesOverview)
        #expect(!second.showWorkspacesOverview)
    }

    @Test("Changing one sidebar does not invalidate another even if it shares data")
    func independentObservationAndControls() {
        let first = WorkspaceSidebarPresentation()
        let second = WorkspaceSidebarPresentation()
        let invalidations = Mutex(0)
        withObservationTracking {
            _ = second.workspaceViewMode
            _ = second.workspacesSectionExpanded
            _ = second.showWorkspaceSearchField
            _ = second.workspaceFilterQuery
        } onChange: {
            invalidations.withLock { $0 += 1 }
        }

        first.workspaceViewMode = .grid
        first.workspacesSectionExpanded = false
        first.toggleSearch()
        first.workspaceFilterQuery = "only in this window"

        #expect(second.workspaceViewMode == .list)
        #expect(second.workspacesSectionExpanded)
        #expect(!second.showWorkspaceSearchField)
        #expect(second.workspaceFilterQuery.isEmpty)
        #expect(invalidations.withLock { $0 } == 0)

        second.workspacesSectionExpanded = false
        #expect(invalidations.withLock { $0 } == 1)
        #expect(first.showWorkspaceSearchField)
        #expect(first.workspaceFilterQuery == "only in this window")
    }
}
