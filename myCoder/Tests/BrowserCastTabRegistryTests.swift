import Foundation
import Testing
import MyCoderUI

@Suite("7.6 · Passive cast selection and exact per-tab capture")
struct BrowserCastTabRegistryTests {
    @Test("Hidden chats have independent default keys and cannot borrow a sibling from another chat")
    func backgroundKeys() {
        let a = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id,
            providerName: "browser", projectID: "p", chatID: "a", tabID: UUID())
        let b = WebBrowserCastLogic.toolKey(current: nil, projectID: "p", chatID: "b")
        #expect(WebBrowserCastLogic.toolKey(current: a, projectID: "p", chatID: "a") == WebBrowserCastLogic.tabKey(for: a))
        #expect(WebBrowserCastLogic.toolKey(current: a, projectID: "p", chatID: "b") == b)
        #expect(WebBrowserCastLogic.toolKey(current: nil, projectID: "p", chatID: "a") != b)
        #expect(WebBrowserCastLogic.toolKey(current: a, projectID: "q", chatID: "a") != WebBrowserCastLogic.tabKey(for: a))
    }

    @Test("Only final browser PNG attachments become chat images")
    func browserAttachments() {
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
        let tail = "ATTACHED_IMAGE:image/png:" + png
        let wrapped = "<untrusted>page\n</untrusted>\n" + tail
        #expect(BrowserChatStill.png(tool: "browser_fetch", result: wrapped) == png)
        #expect(BrowserChatStill.png(tool: "browser_fetch", result: tail) == png)
        #expect(BrowserChatStill.png(tool: "browser_fetch", result: wrapped + "</untrusted>") == nil)
        #expect(BrowserChatStill.png(tool: "browser_fetch", result: "ATTACHED_IMAGE:image/png:YWJj") == nil)
        #expect(BrowserChatStill.png(tool: "run_command", result: wrapped) == nil)
    }

    @Test("Selecting or hiding a tab does not start capture or stop any sibling")
    func independentCasting() throws {
        // Independent tab IDs, same project/provider, and even a repeated ID
        // across different chats. URLs are intentionally not part of the key.
        let firstID = UUID()
        let a1 = tab(chat: "A", id: firstID)
        let a2 = tab(chat: "A", id: UUID())
        let b1 = tab(chat: "B", id: firstID)
        var registry = BrowserCastTabRegistry<String>()

        for (key, name) in [(a1, "A1"), (a2, "A2"), (b1, "B1")] {
            #expect(registry.select(key) { name } == name)
            #expect(!registry.isCasting(key))
            #expect(registry.setCasting(true, tab: key) == name)
            #expect(registry.setCasting(true, tab: key) == nil)
        }

        #expect(registry.select(nil) { "must not create a hidden resource" } == nil)
        #expect(registry.selected == nil)
        #expect(registry.isCasting(a1) && registry.isCasting(a2) && registry.isCasting(b1))
        #expect(registry.setCasting(false, tab: a1) == "A1")
        #expect(registry.setCasting(false, tab: a1) == nil)
        #expect(!registry.isCasting(a1) && registry.isCasting(a2) && registry.isCasting(b1))
        #expect(registry[a1] == "A1")
        #expect(registry.select(a1) { "must reuse the existing tab" } == "A1")
        #expect(!registry.isCasting(a1))
        #expect(registry.setCasting(true, tab: a1) == "A1")
        #expect(registry.isCasting(a2) && registry.isCasting(b1))
    }

    @Test("Another project's tab ID cannot select the owner of a stop request")
    func mismatchedOwnerCannotStop() {
        let id = UUID()
        let owned = tab(chat: "A", id: id)
        let otherProject = BrowserCastTabIdentity(provider: "p", project: "wrong", chat: "A", tab: id)
        var registry = BrowserCastTabRegistry<String>()
        _ = registry.select(owned) { "own" }
        _ = registry.setCasting(true, tab: owned)
        #expect(registry.setCasting(false, tab: otherProject) == nil)
        #expect(registry[otherProject] == nil)
        #expect(registry.isCasting(owned))
    }

    @Test("Explicit tab keys do not conflate sibling tabs, owners, or separators in scope IDs")
    func explicitKeysAreScoped() {
        let id = UUID()
        let a = BrowserCastTabIdentity(provider: "p|x", project: "y", chat: "z", tab: id)
        let b = BrowserCastTabIdentity(provider: "p", project: "x|y", chat: "z", tab: id)
        let c = BrowserCastTabIdentity(provider: "p|x", project: "y", chat: "z", tab: UUID())
        let legacy = BrowserCastTabIdentity(provider: "p|x", project: "y", chat: "z", tab: nil)
        #expect(a.explicitBridgeKey != b.explicitBridgeKey)
        #expect(a.explicitBridgeKey != c.explicitBridgeKey)
        #expect(legacy.explicitBridgeKey == nil)
    }

    @Test("A full extra-tab cap rejects only new extras; switching keeps active and registered tabs")
    func limitsWithoutEviction() {
        let a = BrowserCastTabIdentity(provider: "p", project: "project", chat: "A", tab: nil)
        let b = BrowserCastTabIdentity(provider: "p", project: "project", chat: "B", tab: nil)
        let c = BrowserCastTabIdentity(provider: "p", project: "project", chat: "C", tab: nil)
        let a1 = tab(chat: "A", id: UUID())
        let b1 = tab(chat: "B", id: UUID())
        let overLimit = tab(chat: "B", id: UUID())
        var registry = BrowserCastTabRegistry<String>(extraTabLimit: 2)
        _ = registry.select(a) { "active default" }
        _ = registry.setCasting(true, tab: a)
        _ = registry.select(a1) { "first extra" }
        _ = registry.select(b1) { "second extra" }
        #expect(!registry.canAddTab)
        #expect(registry.select(overLimit) { "should not allocate" } == nil)
        #expect(registry.selected == b1 && registry[overLimit] == nil)
        #expect(registry.extraTabs(ownedBy: a) == [a1])
        #expect(registry.extraTabs(ownedBy: b) == [b1])
        #expect(registry.select(b) { "inactive default" } == "inactive default")
        #expect(registry.select(c) { "another default" } == "another default")
        registry.discardIdleDefaults { _ in true }
        #expect(registry[b] == nil)
        #expect(registry[c] == "another default")
        #expect(registry.isCasting(a))
        #expect(registry[a1] == "first extra" && registry[b1] == "second extra")
    }

    @Test("Closing frees one slot and keeps other captures alive across chats")
    func closeIsScoped() {
        let id = UUID()
        let first = tab(chat: "A", id: id)
        let second = tab(chat: "A", id: UUID())
        let third = tab(chat: "B", id: id)
        var registry = BrowserCastTabRegistry<String>(extraTabLimit: 3)
        for key in [first, second, third] {
            _ = registry.select(key) { key.chat }
            _ = registry.setCasting(true, tab: key)
        }
        #expect(!registry.canAddTab)
        #expect(registry.remove(first) == "A")
        #expect(registry.remove(first) == nil)
        #expect(registry.canAddTab)
        #expect(registry.selected == third)
        #expect(registry.isCasting(second) && registry.isCasting(third))
        #expect(registry.extraTabs(ownedBy: first) == [second])
    }

    @Test("An explicit stop or close attempt cannot revive a pending file preview")
    func pendingFilePreviewCanBeRetired() {
        var navigation = BrowserCastNavigationState()
        let first = UUID()
        navigation.begin(first, startsFileCast: true)
        #expect(navigation.canStartFileCast(after: first))
        navigation.suppressFileCast()
        #expect(navigation.currentID == first)
        #expect(!navigation.canStartFileCast(after: first))
        let second = UUID()
        navigation.begin(second, startsFileCast: true)
        navigation.invalidate()
        #expect(navigation.currentID == nil)
        #expect(!navigation.canStartFileCast(after: second))
    }

    @Test("Superseded navigation cleanup cannot erase the newer file preview")
    func previewCompletionIsExact() {
        var navigation = BrowserCastNavigationState()
        let first = UUID()
        let second = UUID()
        navigation.begin(first, startsFileCast: true)
        navigation.begin(second, startsFileCast: true)
        #expect(!navigation.canStartFileCast(after: first))
        navigation.finish(first)
        #expect(navigation.currentID == second)
        #expect(navigation.canStartFileCast(after: second))
        navigation.finish(second)
        #expect(navigation.currentID == nil)
        #expect(!navigation.canStartFileCast(after: second))
        navigation.begin(second, startsFileCast: false)
        #expect(!navigation.canStartFileCast(after: second))
    }

    @Test("Byte-distinct Unicode owners cannot alias registry resources or sibling selection")
    func byteDistinctOwners() {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        #expect(composed == decomposed)
        #expect(!composed.utf8.elementsEqual(decomposed.utf8))
        let id = UUID()
        let original = BrowserCastTabIdentity(provider: composed, project: composed, chat: composed, tab: id)
        let aliases = [
            BrowserCastTabIdentity(provider: decomposed, project: composed, chat: composed, tab: id),
            BrowserCastTabIdentity(provider: composed, project: decomposed, chat: composed, tab: id),
            BrowserCastTabIdentity(provider: composed, project: composed, chat: decomposed, tab: id)
        ]
        let sibling = BrowserCastTabIdentity(provider: composed, project: composed, chat: composed, tab: UUID())
        #expect(Set([original] + aliases + [sibling]).count == 5)
        #expect(Set(([original] + aliases + [sibling]).compactMap(\.explicitBridgeKey)).count == 5)
        #expect(original.sharesOwner(with: sibling))
        var registry = BrowserCastTabRegistry<String>()
        _ = registry.select(original) { "original" }
        _ = registry.setCasting(true, tab: original)
        for alias in aliases {
            #expect(!original.sharesOwner(with: alias))
            #expect(registry[alias] == nil)
            #expect(registry.setCasting(false, tab: alias) == nil)
            #expect(registry.select(alias) { "different" } == "different")
            #expect(registry.extraTabs(ownedBy: alias) == [alias])
        }
        _ = registry.select(sibling) { "sibling" }
        #expect(registry.extraTabs(ownedBy: original) == [original, sibling])
        #expect(registry[original] == "original" && registry.isCasting(original))
    }

    @Test("An outgoing tool request cannot borrow a Unicode-equivalent owner's explicit cast")
    func byteDistinctToolKey() {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        let config = WebBrowserPanelConfig(providerID: "local-file", providerName: "File",
            projectID: composed, chatID: composed, tabID: UUID())
        let explicit = WebBrowserCastLogic.tabKey(for: config)
        #expect(WebBrowserCastLogic.toolKey(current: config, projectID: composed, chatID: composed) == explicit)
        for (project, chat) in [(decomposed, composed), (composed, decomposed)] {
            let expected = WebBrowserCastLogic.toolKey(current: nil, projectID: project, chatID: chat)
            let captured = WebBrowserCastLogic.toolKey(current: config, projectID: project, chatID: chat)
            #expect(captured.utf8.elementsEqual(expected.utf8))
            #expect(!captured.utf8.elementsEqual(explicit.utf8))
        }
    }

    @MainActor
    @Test("A resolver returning a normalized wire-key alias cannot start capture")
    func castRefusesAliasedBridge() {
        let composed = "\u{00E9}"
        let decomposed = "e\u{0301}"
        let owned = WebBrowserPanelConfig(providerID: "local-file", providerName: "File",
            projectID: composed, chatID: "owner")
        let alias = WebBrowserPanelConfig(providerID: "local-file", providerName: "File",
            projectID: decomposed, chatID: "owner")
        let offeredKey = WebBrowserCastLogic.tabKey(for: alias)
        let exactKey = WebBrowserCastLogic.tabKey(for: owned)
        #expect(offeredKey == exactKey && !offeredKey.utf8.elementsEqual(exactKey.utf8))
        // No profile/token lookup or engine bootstrap. The synchronous stop
        // also runs before the MainActor can schedule a faulty capture.
        let inert = AntiBrowserAutomationBridge(tabKey: offeredKey, apiPort: 1)
        inert.engineBootstrap = nil
        var requests: [Data] = []
        let store = WebBrowserCastStore { key in
            requests.append(Data(key.utf8))
            return inert
        }
        #expect(store.activate(owned))
        defer { store.setCasting(false, for: owned) }
        store.setCasting(true, for: owned)
        #expect(requests == [Data(exactKey.utf8)])
        #expect(!store.isCasting)
        #expect(store.bridge == nil && store.controller == nil)
        #expect(store.navigationError != nil)
    }

    private func tab(chat: String, id: UUID) -> BrowserCastTabIdentity {
        BrowserCastTabIdentity(provider: "p", project: "project", chat: chat, tab: id)
    }
}
