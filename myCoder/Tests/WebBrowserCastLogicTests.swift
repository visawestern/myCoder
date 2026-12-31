import Testing
import Foundation
import CoreGraphics
@testable import myCoder

/// Choosing what the PiP shows does not decide when capture starts. Tab
/// identity must match the existing local-browser bridge when it is the default.
@Suite("Browser cast — tab identity and PiP geometry")
struct WebBrowserCastLogicTests {

    private func config(
        _ provider: String,
        project: String = "p1",
        chat: String = "c1"
    ) -> WebBrowserPanelConfig {
        WebBrowserPanelConfig(
            providerID: provider,
            providerName: provider,
            projectID: project,
            chatID: chat
        )
    }

    @Test("The visible panel tab wins over the remembered cast tab")
    func visiblePanelWins() {
        let visible = config("qwen")
        let remembered = config("kimi")
        #expect(WebBrowserCastLogic.displayConfig(
            panelConfig: visible,
            castConfig: remembered
        ) == visible)
    }

    @Test("A hidden panel can display the remembered tab without starting capture")
    func hiddenPanelKeepsSelection() {
        let remembered = config("kimi")
        #expect(WebBrowserCastLogic.displayConfig(
            panelConfig: nil,
            castConfig: remembered
        ) == remembered)
    }

    @Test("The PiP thumbnail keeps a 16:9 frame")
    func pipAspectRatio() {
        let size = WebBrowserCastLogic.thumbnailSize(width: 220)
        #expect(size.width == 220)
        #expect(abs(size.height - 123.75) < 0.001)
    }

    @Test("The cast uses the same tab key as the chat bridge")
    func sameTabKey() {
        let tab = config("kimi", project: "proj", chat: "chat")
        #expect(WebBrowserCastLogic.tabKey(for: tab)
                == AntiBrowserTabManager.makeKey(providerID: "kimi",
                                                 projectID: "proj",
                                                 chatID: "chat"))
    }


    @Test("Background requests keep the saved project instead of the visible project's tab")
    func capturedToolKeyIgnoresForeignPanel() throws {
        let chat = "chat-a", project = "/synthetic/project-a"
        let owner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: project, storedDirectory: project)
        let foreignPanels = [
            config(AntiBrowserSessionProvider.id, project: "/synthetic/project-b", chat: chat),
            config(AntiBrowserSessionProvider.id, project: project, chat: "chat-b")
        ]
        for panel in foreignPanels {
            let key = try #require(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: chat))
            #expect(key.wireKey == AntiBrowserTabManager.makeKey(
                providerID: AntiBrowserSessionProvider.id, projectID: project, chatID: chat))
            #expect(key.wireKey != WebBrowserCastLogic.tabKey(for: panel))
        }
    }

    @Test("Only the exact owned captured sibling tab keeps its bridge key")
    func capturedToolKeySibling() throws {
        let chat = "chat-a", project = "/synthetic/café"
        let owner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: project, storedDirectory: project)
        let tab = UUID()
        let panel = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "Browser",
            projectID: project, chatID: chat, tabID: tab)
        let aliasedPanel = WebBrowserPanelConfig(providerID: AntiBrowserSessionProvider.id, providerName: "Browser",
            projectID: "/synthetic/café", chatID: chat, tabID: tab)
        let ownedKey = try #require(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: chat))
        #expect(ownedKey.wireKey == WebBrowserCastLogic.tabKey(for: panel))
        #expect(ownedKey.tabID == tab)
        #expect(ownedKey.wireKey(forSession: chat) == ownedKey.wireKey)
        #expect(ownedKey.wireKey(forSession: "chat-b") == nil)
        #expect(ownedKey.wireKey(forSession: nil) == nil)
        let aliasKey = try #require(WebBrowserCastLogic.capturedToolKey(panel: aliasedPanel, owner: owner, sessionID: chat))
        #expect(aliasKey.tabID == nil)
        #expect(!aliasKey.matches(wireKey: WebBrowserCastLogic.tabKey(for: aliasedPanel)))
    }

    @Test("Unbound or ambiguous requests never fall back to a visible session")
    func capturedToolKeyRequiresOwner() throws {
        let panel = config(AntiBrowserSessionProvider.id, project: "/synthetic/project", chat: "visible")
        let standalone = ChatSession.standaloneProjectKey
        let owner = OrdinaryStoredHistoryOwner(sessionID: "chat", storedProjectID: standalone, storedDirectory: standalone)
        let rowWithoutExactPath = OrdinaryStoredHistoryOwner(sessionID: "chat",
            storedProjectID: "/synthetic/project", storedDirectory: "/synthetic/other")
        let ambiguous = OrdinaryStoredHistoryOwner(sessionID: "chat|other",
            storedProjectID: "/synthetic/project", storedDirectory: "/synthetic/project")
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: nil, sessionID: "visible") == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: nil) == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: "visible") == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: rowWithoutExactPath, sessionID: "chat") == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: ambiguous, sessionID: "chat|other") == nil)
        let key = try #require(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: "chat"))
        #expect(key.wireKey == AntiBrowserTabManager.makeKey(
            providerID: AntiBrowserSessionProvider.id, projectID: standalone, chatID: "chat"))
    }

    @Test("First send cannot acquire a browser key from a different newly saved project")
    func unsavedBrowserOwnerRequiresInitialProject() throws {
        let chat = "new-chat", project = "/synthetic/project-a", foreign = "/synthetic/project-b"
        let owner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: project, storedDirectory: project)
        let foreignOwner = OrdinaryStoredHistoryOwner(sessionID: chat, storedProjectID: foreign, storedDirectory: foreign)
        let panel = config(AntiBrowserSessionProvider.id, project: foreign, chat: chat)
        let trusted = (projectID: project, contextRoot: project, toolRoot: project)
        let key = try #require(WebBrowserCastLogic.capturedToolKey(
            panel: panel, owner: owner, sessionID: chat, newChatProject: trusted))
        #expect(key.wireKey == AntiBrowserTabManager.makeKey(
            providerID: AntiBrowserSessionProvider.id, projectID: project, chatID: chat))
        #expect(WebBrowserCastLogic.capturedToolKey(
            panel: panel, owner: foreignOwner, sessionID: chat, newChatProject: trusted) == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: chat,
            newChatProject: (project, foreign, project)) == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: owner, sessionID: chat,
            newChatProject: (project, project, foreign)) == nil)

        let standalone = ChatSession.standaloneProjectKey
        let standaloneOwner = OrdinaryStoredHistoryOwner(
            sessionID: chat, storedProjectID: standalone, storedDirectory: standalone)
        for contextRoot in ["", standalone] {
            let standaloneKey = try #require(WebBrowserCastLogic.capturedToolKey(
                panel: panel, owner: standaloneOwner, sessionID: chat,
                newChatProject: (standalone, contextRoot, "/synthetic/tool-root")))
            #expect(standaloneKey.wireKey == AntiBrowserTabManager.makeKey(
                providerID: AntiBrowserSessionProvider.id, projectID: standalone, chatID: chat))
        }
        #expect(WebBrowserCastLogic.capturedToolKey(panel: panel, owner: standaloneOwner, sessionID: chat,
            newChatProject: (standalone, foreign, "/synthetic/tool-root")) == nil)
        #expect(WebBrowserCastLogic.capturedToolKey(
            panel: panel, owner: standaloneOwner, sessionID: chat, newChatProject: trusted) == nil)
    }

    @Test("A bridge key is independent of the tab label")
    func labelChangesDoNotRetarget() {
        let id = UUID()
        let first = WebBrowserPanelConfig(providerID: "local-file", providerName: "First",
                                          projectID: "project", chatID: "chat", tabID: id)
        let renamed = WebBrowserPanelConfig(providerID: "local-file", providerName: "Renamed",
                                            projectID: "project", chatID: "chat", tabID: id)
        #expect(WebBrowserCastLogic.tabKey(for: first) == WebBrowserCastLogic.tabKey(for: renamed))
        #expect(WebBrowserCastLogic.tabKey(for: first)
                != WebBrowserCastLogic.tabKey(for: config("local-file", project: "project", chat: "chat")))
    }
}
