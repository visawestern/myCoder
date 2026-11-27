import Foundation
import Testing
@testable import myCoder

@Suite("Chat older-messages block")
struct ChatOlderMessagesVisibilityLogicTests {
    @Test func hiddenOnStartScreen() {
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, messageCount: 0, hasSession: false))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, messageCount: 0, hasSession: true))
    }

    @Test func visibleOnlyForLoadedChatWithMorePages() {
        #expect(ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, messageCount: 5, hasSession: true))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: false, messageCount: 5, hasSession: true))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, messageCount: 5, hasSession: false))
    }
}
