import Foundation
import Testing
@testable import MyCoderCore

/// Непокрытые ветви `UserMessageNavigatorLogic`: границы окна, шаги навигации,
/// вставки и выбор сообщения по видимому прямоугольнику. Чистая логика.
@Suite("Навигация по сообщениям пользователя — граничные ветви")
struct UserMessageNavigatorEdgeTests {

    @Test("windowRange: пустой список, границы и выход за индексы")
    func windowRangeBranches() {
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 5, total: 0) == 0..<0)
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 0, total: 3, radius: 1) == 0..<2)
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 2, total: 3, radius: 1) == 1..<3)
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: -5, total: 3, radius: 1) == 0..<2)
        #expect(UserMessageNavigatorLogic.windowRange(currentIndex: 99, total: 3, radius: 1) == 1..<3)
    }

    @Test("top/bottom inset: пропорционально числу пропущенных записей")
    func insetBranches() {
        #expect(UserMessageNavigatorLogic.topInsetHeight(windowStart: 3, itemHeight: 10) == 30)
        #expect(UserMessageNavigatorLogic.bottomInsetHeight(windowEnd: 7, total: 10, itemHeight: 10) == 30)
        #expect(UserMessageNavigatorLogic.bottomInsetHeight(windowEnd: 12, total: 10, itemHeight: 10) == 0)
    }

    @Test("steppedIndex: границы и пустой список")
    func steppedIndexBranches() {
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 2, direction: .up, messageCount: 5) == 1)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 2, direction: .down, messageCount: 5) == 3)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 0, direction: .up, messageCount: 5) == nil)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 4, direction: .down, messageCount: 5) == nil)
        #expect(UserMessageNavigatorLogic.steppedIndex(from: 0, direction: .down, messageCount: 0) == nil)
    }

    @Test("currentUserMessageID: nil-прямоугольник и пустые кадры")
    func currentMessageNilGuards() {
        let messages = [Message(role: .user, content: "hi", isFinished: true)]
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: nil, frames: ["a": CGRect(x: 0, y: 0, width: 10, height: 10)],
            messages: messages) == nil)
        #expect(UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 0, width: 10, height: 20), frames: [:],
            messages: messages) == nil)
    }

    @Test("currentUserMessageID: сообщение в полосе и последнее выше")
    func currentMessageSelection() {
        let m1 = Message(role: .user, content: "one", isFinished: true)
        let m2 = Message(role: .user, content: "two", isFinished: true)
        let frames = [
            m1.id: CGRect(x: 0, y: 0, width: 10, height: 10),
            m2.id: CGRect(x: 0, y: 20, width: 10, height: 10)
        ]
        // Середина viewport 25 попадает в полосу m2 (20..30).
        let inBand = UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 15, width: 10, height: 20),
            frames: frames, messages: [m1, m2])
        #expect(inBand == m2.id)
        // Середина 15 — выше обоих? m1 заканчивается на 10 → «последнее выше» = m1.
        let above = UserMessageNavigatorLogic.currentUserMessageID(
            visibleRect: CGRect(x: 0, y: 5, width: 10, height: 20),
            frames: frames, messages: [m1, m2])
        #expect(above == m1.id)
    }
}
