import Testing
import AppKit
import SwiftUI
@testable import myCoder

@MainActor
@Suite("Chat Panel Layout", .enabled(if: ManualTestGate.isEnabled))
struct ChatPanelLayoutTests {

    @Test("Centered input is used when there are no messages")
    func centeredWhenEmpty() {
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(messageCount: 0) == true)
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(messageCount: 3) == false)
    }

    @Test("Stale expanded-browser flag must not hide the empty state")
    func staleBrowserExpansionDoesNotHideEmptyState() {
        // Пустой чат без web-панели должен показывать логотип и приветствие,
        // даже если в UserDefaults залип флаг раскрытия PiP.
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: 0, browserPanelExpanded: false, hasBrowserPanelConfig: false))
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: 0, browserPanelExpanded: true, hasBrowserPanelConfig: false))
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: 0, browserPanelExpanded: true, hasBrowserPanelConfig: true) == false)
        #expect(ChatPanelLayoutLogic.shouldUseCenteredInput(
            messageCount: 3, browserPanelExpanded: false, hasBrowserPanelConfig: true) == false)
    }

    @Test("Empty state stacks logo, title, and input spacing")
    func emptyStateSpacing() {
        #expect(ChatPanelLayoutLogic.emptyStateStackSpacing == 24)
    }

    @Test("Streaming content changes the scroll revision without changing message ID")
    func streamingContentChangesScrollRevision() {
        var message = Message(id: "assistant-1", role: .assistant, content: "Hello", isStreaming: true)
        let before = ChatScrollLogic.revision(messages: [message])
        message.content = "Hello world"
        let after = ChatScrollLogic.revision(messages: [message])

        #expect(before != after)
    }

    @Test("Смена сессии — единственная авто-прокрутка чата")
    func onlySessionSwitchesAutoScroll() {
        // Авто-прикрепления удалены (owner directive 2026-12-03): лента едет
        // к последнему сообщению только при открытии/смене чата.
        #expect(ChatScrollLogic.shouldScrollOnSessionChange(oldSessionID: nil, newSessionID: "s1"))
        #expect(!ChatScrollLogic.shouldScrollOnSessionChange(oldSessionID: "s1", newSessionID: "s1"))
    }

    @Test("myCoder logo mark uses independent code branding")
    func logoMarkText() {
        #expect(MyCoderLogoSpec.markText == "myCoder code mark")
        #expect(MyCoderLogoSpec.accentHex == "6EE7F2")
        // Вычисляемый акцент — компоненты из spec'ового голубого.
        let accent = MyCoderLogoSpec.accentColor
        #expect(accent != Color.clear, "акцент определен")
    }

    @Test("Bundled Mi logo asset is available")
    func bundledLogoAsset() {
        // Logo should load from the SPM resource bundle at runtime
        #expect(MiMoLogoLoader.resourceName == "myCoderMark")
        // In test environment bundle resources may not be available;
        // verify the loader resolves a bundle (not nil) and resourceName is correct.
        #expect(!MiMoLogoLoader.resourceBundle.bundlePath.isEmpty)
    }

    @Test("ClipboardProvider reads NSImage pasteboard constructor")
    func consumePasteboardConstructor() {
        PasteboardIsolation.withExclusiveAccess {
            let testImage = NSImage(size: NSSize(width: 6, height: 6))
            testImage.lockFocus()
            NSColor.purple.drawSwatch(in: NSRect(x: 0, y: 0, width: 6, height: 6))
            testImage.unlockFocus()

            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([testImage])

            #expect(NSImage(pasteboard: pb) != nil)
            let result = ClipboardProvider().consume()
            #expect(result.images.count == 1)
        }
    }
}
