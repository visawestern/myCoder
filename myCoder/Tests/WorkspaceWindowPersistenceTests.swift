import Foundation
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderTestSupport
import MyCoderUI

@MainActor
@Suite("Workspace window navigation persistence")
struct WorkspaceWindowPersistenceTests {
    @Test func closingAndRestoringAnOwnedSceneKeepsOtherWindowsAndPrefsIntact() {
        let defaults = TestDefaults("workspace-window-persistence")
        let bridge = DatabaseBridge(db: .createInMemory())
        let old = Workspace(id: "old", name: "Legacy Project", path: "/fixtures/legacy-project")
        let alpha = Workspace(id: "alpha", name: "Alpha", path: "/fixtures/alpha")
        let beta = Workspace(id: "beta", name: "Beta", path: "/fixtures/beta")
        let legacyTab = ChatTab(id: "legacy-tab", title: "Legacy chat", directory: old.path)
        let scopeA = WorkspaceWindowPersistenceScope.scene(UUID())
        let scopeB = WorkspaceWindowPersistenceScope.scene(UUID())
        defaults.set(old.id, forKey: "com.mycoder.lastWorkspaceID")
        defaults.set([old.id], forKey: "com.mycoder.openProjectTabs")
        defaults.set([old.id], forKey: "com.mycoder.recentProjectTabs")
        defaults.set(ChatTabStripLogic.encode([legacyTab]), forKey: ChatTabStripLogic.defaultsKey)
        defaults.set(ChatTabStripLogic.encode([legacyTab]), forKey: ChatTabStripLogic.recentlyClosedDefaultsKey)
        defaults.set("untouched-provider", forKey: "com.mycoder.preferredProviderID")
        let main = AppState(defaults: defaults, databaseBridge: bridge)
        let a = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scopeA)
        let b = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scopeB)
        for window in [main, a, b] { window.workspaces = [old, alpha, beta] }
        #expect(main.openChatTabs == [legacyTab])
        #expect(main.openProjectTabIDs == [old.id])
        #expect(a.openProjectTabIDs.isEmpty && a.openChatTabs.isEmpty)
        #expect(b.recentlyClosedChatTabs.isEmpty)
        a.restoreLastWorkspace()
        b.restoreLastWorkspace()
        #expect(a.selectedWorkspace == nil && b.selectedWorkspace == nil)

        #expect(a.selectProjectTab(id: alpha.id))
        #expect(b.selectProjectTab(id: beta.id))
        a.registerChatTab(for: ChatSession(id: "alpha-open", title: "Alpha open", directory: alpha.path))
        a.registerChatTab(for: ChatSession(id: "alpha-closing", title: "Alpha closing", directory: alpha.path))
        a.closeChatTab(id: "alpha-closing")
        b.registerChatTab(for: ChatSession(id: "beta-open", title: "Beta open", directory: beta.path))

        let reopenedA = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scopeA)
        let reopenedB = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scopeB)
        reopenedA.workspaces = [old, alpha, beta]
        reopenedB.workspaces = [old, alpha, beta]
        reopenedA.restoreLastWorkspace()
        reopenedB.restoreLastWorkspace()
        #expect(reopenedA.selectedWorkspace?.id == alpha.id)
        #expect(reopenedB.selectedWorkspace?.id == beta.id)
        #expect(reopenedA.openProjectTabIDs == [alpha.id])
        #expect(reopenedB.recentProjectTabIDs == [beta.id])
        #expect(reopenedA.openChatTabs.map(\.id) == ["alpha-open"])
        #expect(reopenedA.recentlyClosedChatTabs.map(\.id) == ["alpha-closing"])
        #expect(reopenedB.openChatTabs.map(\.id) == ["beta-open"])
        #expect(reopenedB.recentlyClosedChatTabs.isEmpty)

        reopenedA.clearInMemoryState()
        #expect(defaults.data(forKey: scopeA.key(.openChatTabs)) == nil)
        #expect(defaults.data(forKey: scopeA.key(.recentlyClosedChatTabs)) == nil)
        #expect(defaults.data(forKey: scopeB.key(.openChatTabs)) != nil)
        #expect(defaults.string(forKey: "com.mycoder.lastWorkspaceID") == old.id)
        #expect(ChatTabStripLogic.decode(defaults.data(forKey: ChatTabStripLogic.defaultsKey)) == [legacyTab])
        #expect(defaults.string(forKey: "com.mycoder.preferredProviderID") == "untouched-provider")
    }

    @Test func sceneRestoresItsExplicitStandaloneChoiceAndNotUnknownProjects() {
        let defaults = TestDefaults("workspace-standalone-restoration")
        let bridge = DatabaseBridge(db: .createInMemory())
        let scope = WorkspaceWindowPersistenceScope.scene(UUID())
        let workspace = Workspace(id: "other-project", name: "Other", path: "/fixtures/other")
        defaults.set(ChatSession.standaloneProjectKey, forKey: scope.key(.lastWorkspaceID))
        let reopened = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scope)
        reopened.workspaces = [workspace]
        reopened.restoreLastWorkspace()
        #expect(reopened.selectedWorkspace?.id == ChatSession.standaloneProjectKey)

        defaults.set("removed-project", forKey: scope.key(.lastWorkspaceID))
        let missing = AppState(defaults: defaults, databaseBridge: bridge, windowPersistence: scope)
        missing.workspaces = [workspace]
        missing.restoreLastWorkspace()
        #expect(missing.selectedWorkspace == nil)
        #expect(defaults.string(forKey: scope.key(.lastWorkspaceID)) == "removed-project")
    }
}
