import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

@MainActor
@Suite("Browser cast input feedback")
struct BrowserCastInputFeedbackTests {
    private var blocked: NSError { NSError(domain: "AntiBrowserBridge", code: 21) }

    @Test("Active-tab refusal is visible and actual input success clears it")
    func blocksOnlyCheckedInput() async throws {
        let bridge = AntiBrowserAutomationBridge(tabKey: "synthetic-input", apiPort: 1, profileDir: nil)
        let controller = ScreencastController(bridge: bridge)
        let receipt = try #require(controller.inputReceipt)
        #expect(!controller.inputBlocked)
        await controller.performInput(receipt: receipt) { throw NSError(domain: "Other", code: 21) }
        await controller.performInput(receipt: receipt) { throw NSError(domain: "AntiBrowserBridge", code: 11) }
        #expect(!controller.inputBlocked)
        await controller.performInput(receipt: receipt) { throw blocked }
        #expect(controller.inputBlocked)
        #expect(controller.failure == nil)
        // A successful no-op scroll cannot prove a valid active tab.
        await controller.performInput(receipt: receipt, clearOnSuccess: false) {}
        #expect(controller.inputBlocked)
        await controller.performInput(receipt: receipt) {}
        #expect(!controller.inputBlocked)
    }

    @Test("Stopping a cast clears feedback and ignores a late refusal")
    func stopRetiresFeedback() async throws {
        let bridge = AntiBrowserAutomationBridge(tabKey: "synthetic-input", apiPort: 1, profileDir: nil)
        let controller = ScreencastController(bridge: bridge)
        let receipt = try #require(controller.inputReceipt)
        await controller.performInput(receipt: receipt) { throw blocked }
        #expect(controller.inputBlocked)
        await controller.performInput(receipt: receipt) {
            controller.stop()
            throw blocked
        }
        #expect(!controller.inputBlocked)
        #expect(controller.inputReceipt == nil)
        var didRunQueuedAction = false
        await controller.performInput(receipt: receipt) {
            didRunQueuedAction = true
            throw blocked
        }
        #expect(!didRunQueuedAction)
        #expect(!controller.inputBlocked)
    }

    @Test("Input feedback follows interface language")
    func followsLocale() {
        let en = AppLocalization.string(.locBrowserInputWrongActiveTab, language: .english)
        let ru = AppLocalization.string(.locBrowserInputWrongActiveTab, language: .russian)
        #expect(en == "Input blocked: select this tab in AntiBrowser and try again.")
        #expect(ru == "Ввод остановлен: выберите эту вкладку в AntiBrowser и повторите попытку.")
    }
}
