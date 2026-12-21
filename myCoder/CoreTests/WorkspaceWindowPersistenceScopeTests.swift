import Foundation
import Testing
import MyCoderCore
import MyCoderTestSupport

@Suite("Window navigation persistence namespaces")
struct WorkspaceWindowPersistenceScopeTests {
    @Test func primaryKeysStayCompatibleAndSceneKeysNeverOverlap() {
        let primary = WorkspaceWindowPersistenceScope.primary
        #expect(primary.key(.lastWorkspaceID) == "com.mycoder.lastWorkspaceID")
        #expect(primary.key(.openProjectTabs) == "com.mycoder.openProjectTabs")
        #expect(primary.key(.recentProjectTabs) == "com.mycoder.recentProjectTabs")
        #expect(primary.key(.openChatTabs) == ChatTabStripLogic.defaultsKey)
        #expect(primary.key(.recentlyClosedChatTabs) == ChatTabStripLogic.recentlyClosedDefaultsKey)

        let firstID = UUID()
        let first = WorkspaceWindowPersistenceScope.scene(firstID)
        let second = WorkspaceWindowPersistenceScope.scene(UUID())
        let keys = WorkspaceWindowPersistenceScope.Key.allCases
        let legacy = Set(keys.map(primary.key))
        let firstKeys = Set(keys.map(first.key))
        let secondKeys = Set(keys.map(second.key))
        #expect(firstKeys.count == keys.count)
        #expect(firstKeys.isDisjoint(with: legacy))
        #expect(secondKeys.isDisjoint(with: legacy))
        #expect(firstKeys.isDisjoint(with: secondKeys))
        #expect(first.key(.lastWorkspaceID) == WorkspaceWindowPersistenceScope.scene(firstID).key(.lastWorkspaceID))
    }

    @Test func windowsShareDefaultsWithoutReadingOrRemovingEachOthersTabs() {
        let defaults = TestDefaults("navigation-namespaces")
        defaults.set("shared-application-value", forKey: "com.mycoder.preferredProviderID")
        let primary = WorkspaceWindowPersistenceScope.primary
        let id = UUID()
        let first = WorkspaceWindowPersistenceScope.scene(id)
        let second = WorkspaceWindowPersistenceScope.scene(UUID())
        for (index, scope) in [primary, first, second].enumerated() {
            let tab = ChatTab(id: "id-\(index)", title: "Title \(index)", directory: "standalone", isPinned: index == 1)
            defaults.set(ChatTabStripLogic.encode([tab]), forKey: scope.key(.openChatTabs))
            defaults.set(ChatTabStripLogic.encode([tab]), forKey: scope.key(.recentlyClosedChatTabs))
            defaults.set(["project-\(index)"], forKey: scope.key(.openProjectTabs))
            defaults.set(["recent-\(index)"], forKey: scope.key(.recentProjectTabs))
            defaults.set("project-\(index)", forKey: scope.key(.lastWorkspaceID))
        }
        let relaunched = WorkspaceWindowPersistenceScope.scene(id)
        let tabs = ChatTabStripLogic.decode(defaults.data(forKey: relaunched.key(.openChatTabs)))
        #expect(tabs.first?.id == "id-1")
        #expect(tabs.first?.isPinned == true)
        #expect(defaults.stringArray(forKey: relaunched.key(.openProjectTabs)) == ["project-1"])
        #expect(defaults.stringArray(forKey: relaunched.key(.recentProjectTabs)) == ["recent-1"])
        #expect(defaults.string(forKey: relaunched.key(.lastWorkspaceID)) == "project-1")
        defaults.removeObject(forKey: relaunched.key(.openChatTabs))
        defaults.removeObject(forKey: relaunched.key(.recentlyClosedChatTabs))
        #expect(defaults.data(forKey: relaunched.key(.openChatTabs)) == nil)
        #expect(defaults.data(forKey: relaunched.key(.recentlyClosedChatTabs)) == nil)
        for scope in [primary, second] {
            #expect(defaults.data(forKey: scope.key(.openChatTabs)) != nil)
            #expect(defaults.data(forKey: scope.key(.recentlyClosedChatTabs)) != nil)
        }
        #expect(defaults.string(forKey: "com.mycoder.preferredProviderID") == "shared-application-value")
    }
}
