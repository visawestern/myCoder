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
