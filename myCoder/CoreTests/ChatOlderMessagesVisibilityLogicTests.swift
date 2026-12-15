import Foundation
import Testing
@testable import MyCoderCore

@Suite("Chat older-messages block")
struct ChatOlderMessagesVisibilityLogicTests {
    @Test func hiddenOnStartScreen() {
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: nil, messageCount: 0, hasSession: false))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: nil, messageCount: 0, hasSession: true))
    }

    @Test func visibleOnlyForLoadedChatWithMorePages() {
        #expect(ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: nil, messageCount: 5, hasSession: true))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: false, windowStart: nil, messageCount: 5, hasSession: true))
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: nil, messageCount: 5, hasSession: false))
    }

    @Test func firstMessageHidesStaleMoreFlag() {
        // Индекс 0 — первая строка чата; выше ничего нет, даже если флаг
        // остался true от старого состояния/дефолта.
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: 0, messageCount: 2, hasSession: true))
    }

    @Test func knownIndexDrivesVisibility() {
        // Индекс 4 — выше есть четыре строки, даже если флаг пагинации уже
        // опущен: решение принимает индекс первой строки, а не залипший флаг.
        #expect(ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: false, windowStart: 4, messageCount: 20, hasSession: true))
        // Индекс 0 — первая строка чата; флаг true от старого состояния
        // ничего не меняет.
        #expect(!ChatOlderMessagesVisibilityLogic.shouldShow(
            hasMoreMessages: true, windowStart: 0, messageCount: 20, hasSession: true))
    }
}
