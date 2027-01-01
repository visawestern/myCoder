import Foundation
import CoreGraphics
import Testing
import MyCoderCore
import MyCoderStorage
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Local-file browser presentation restoration", .serialized, .timeLimit(.minutes(1)))
struct BrowserCastRestorationTests {
    @Test("The same file cast, frame and bridge survive hide, thumbnail and toolbar restoration")
    func sameFileRestoresWithoutNavigation() async throws {
        // Truly decodable red 2 × 3 PNG, not only its signature.
        let imageData = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAADCAYAAAC56t6BAAAAEUlEQVR4nGP4z8DwH4QZMBgAoXkL9U3EmgcAAAAASUVORK5CYII="))
        let original = WebBrowserPanelConfig(providerID: "local-file", providerName: "Local file",
            projectID: "/synthetic/project", chatID: "owner", tabID: UUID())
        let exactKey = WebBrowserCastLogic.tabKey(for: original)
        let session = ChatSession(id: "owner", directory: "/synthetic/project")
        let otherSession = ChatSession(id: "other", directory: session.directory)
        let file = URL(fileURLWithPath: "/synthetic/project/reports/first #page.html")
        let bridge = AntiBrowserAutomationBridge(tabKey: exactKey, apiPort: 1, profileDir: nil)
        bridge.engineBootstrap = nil
        var resolutions: [String] = []
        var navigationURLs: [String] = []
        var frameKeys: [String] = []
        let cast = WebBrowserCastStore(navigateBridge: { observed, url in
            #expect(observed === bridge)
            navigationURLs.append(url)
        }, captureFrame: { observed in
            #expect(observed === bridge)
            frameKeys.append(observed.tabKey)
            return (data: imageData, cssSize: CGSize(width: 2, height: 3))
        }, resolveBridge: { key in
            resolutions.append(key)
            return bridge
        })
        let panel = WebBrowserPanelPresentation(cast: cast)
        let ownerWindow = NSObject(), otherWindow = NSObject()

        #expect(panel.open(original))
        defer { cast.setCasting(false, for: original) }
        #expect(resolutions.isEmpty && !cast.isCasting && cast.controller == nil)
        let target = try #require(panel.prepareFile(file, workspace: nil, session: session))
        #expect(target.url == file && target.config == original)
        // Exact route used by the real file-menu dispatch.
        await cast.navigate(to: target.url, displayName: file.lastPathComponent, for: target.config)
        let controller = try #require(cast.controller)
        #expect(cast.bridge === bridge && controller.isActive && cast.isCasting)
        // Await real production controller's decoded frame before restoring.
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while controller.frame == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let frame = try #require(controller.frame)
        #expect(frame.width == 2 && frame.height == 3)
        #expect(controller.viewportSize == CGSize(width: 2, height: 3))
        #expect(!frameKeys.isEmpty && frameKeys.allSatisfy { $0 == exactKey })
        #expect(navigationURLs == [file.absoluteString] && resolutions == [exactKey])

        panel.toggle(in: ownerWindow, workspace: nil, session: session)
        #expect(panel.visibleConfig == nil && cast.config == original)
        #expect(cast.controller === controller && controller.frame === frame && cast.isCasting)
        #expect(panel.toggleAction(in: otherWindow, workspace: nil, session: session) == nil)
        #expect(!panel.restoreThumbnail(original, in: otherWindow, workspace: nil, session: session))
        #expect(!panel.restoreThumbnail(original, in: ownerWindow, workspace: nil, session: otherSession))
        #expect(panel.visibleConfig == nil)
        #expect(panel.restoreThumbnail(original, in: ownerWindow, workspace: nil, session: session))
        #expect(panel.visibleConfig == original && cast.controller === controller && cast.bridge === bridge)
        #expect(controller.frame === frame && cast.isCasting)

        panel.toggle(in: ownerWindow, workspace: nil, session: session)
        #expect(panel.toggleAction(in: ownerWindow, workspace: nil, session: session) == .show(original))
        panel.toggle(in: ownerWindow, workspace: nil, session: session)
        #expect(panel.visibleConfig == original && cast.config == original)
        #expect(cast.controller === controller && cast.bridge === bridge && controller.frame === frame)
        #expect(navigationURLs == [file.absoluteString] && resolutions == [exactKey])
    }

    @Test("A delayed thumbnail cannot replace another current sibling or borrow a different live window")
    func staleThumbnailCannotRetarget() {
        var resolutions = 0
        let sibling = WebBrowserPanelConfig(providerID: "local-file", providerName: "File",
            projectID: "/synthetic/project", chatID: "owner", tabID: UUID())
        let original = WebBrowserPanelConfig(providerID: sibling.providerID, providerName: sibling.providerName,
            projectID: sibling.projectID, chatID: sibling.chatID, tabID: UUID())
        let session = ChatSession(id: sibling.chatID, directory: sibling.projectID)
        let cast = WebBrowserCastStore(resolveBridge: { key in
            resolutions += 1
            let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: 1, profileDir: nil)
            bridge.engineBootstrap = nil
            return bridge
        })
        let panel = WebBrowserPanelPresentation(cast: cast)
        let originalWindow = NSObject()
        let otherWindow = NSObject()
        #expect(panel.open(original))
        #expect(panel.open(sibling))
        #expect(!panel.restoreThumbnail(original, in: originalWindow, workspace: nil, session: session))
        #expect(panel.visibleConfig == sibling && cast.config == sibling)
        panel.hide(in: originalWindow)
        #expect(panel.toggleAction(in: otherWindow, workspace: nil, session: session) == nil)
        #expect(!panel.restoreThumbnail(sibling, in: otherWindow, workspace: nil, session: session))
        #expect(panel.visibleConfig == nil && cast.config == sibling)
        #expect(panel.restoreThumbnail(sibling, in: originalWindow, workspace: nil, session: session))
        #expect(panel.visibleConfig == sibling && cast.config == sibling)
        #expect(resolutions == 0 && cast.controller == nil && !cast.isCasting)
    }
}
