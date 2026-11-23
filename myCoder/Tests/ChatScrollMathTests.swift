import Foundation
import Testing
@testable import myCoder

/// Покрытие чистой математики скролла (ChatScrollMath) и Snapshot.
@MainActor
@Suite("ChatScrollMath — offset-математика и снапшоты")
struct ChatScrollMathTests {

    // MARK: - targetOffset

    @Test("targetOffset: обычный скролл")
    func targetNormal() {
        #expect(ChatScrollMath.targetOffset(current: 100, delta: 20, maxOffset: 500) == 120)
    }

    @Test("targetOffset: не даёт уйти в минус")
    func targetClampsBelowZero() {
        #expect(ChatScrollMath.targetOffset(current: 5, delta: -20, maxOffset: 500) == 0)
    }

    @Test("targetOffset: не даёт уйти за maxOffset")
    func targetClampsAboveMax() {
        #expect(ChatScrollMath.targetOffset(current: 490, delta: 100, maxOffset: 500) == 500)
    }

    @Test("targetOffset: отрицательный maxOffset трактуется как 0")
    func targetNegativeMaxOffset() {
        #expect(ChatScrollMath.targetOffset(current: 10, delta: 5, maxOffset: -3) == 0)
    }

    // MARK: - maxOffset

    @Test("maxOffset: высота контента минус вьюпорт")
    func maxOffsetBasic() {
        #expect(ChatScrollMath.maxOffset(contentHeight: 1000, viewportHeight: 300) == 700)
    }

    @Test("maxOffset: контент меньше вьюпорта → 0")
    func maxOffsetZeroWhenContentSmall() {
        #expect(ChatScrollMath.maxOffset(contentHeight: 200, viewportHeight: 300) == 0)
    }

    // MARK: - isAtBottom / isAtTop

    @Test("isAtBottom: у самого низа и в пределах slack")
    func atBottomVariants() {
        #expect(ChatScrollMath.isAtBottom(offset: 499, maxOffset: 500))
        #expect(ChatScrollMath.isAtBottom(offset: 500, maxOffset: 500))
        #expect(ChatScrollMath.isAtBottom(offset: 498, maxOffset: 500, slack: 3))
        #expect(!ChatScrollMath.isAtBottom(offset: 100, maxOffset: 500))
        #expect(ChatScrollMath.isAtBottom(offset: 0, maxOffset: 0))
    }

    @Test("isAtTop: у верха и с slack")
    func atTopVariants() {
        #expect(ChatScrollMath.isAtTop(offset: 0))
        #expect(ChatScrollMath.isAtTop(offset: 1))
        #expect(ChatScrollMath.isAtTop(offset: 2, slack: 2))
        #expect(!ChatScrollMath.isAtTop(offset: 5))
    }

    // MARK: - followedOffset

    @Test("followedOffset: центрирует низ последнего сообщения")
    func followedCenters() {
        // низ = 400, вьюпорт 200 → центр = 400 - 100 = 300
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 400, viewportHeight: 200, maxOffset: 1000) == 300)
    }

    @Test("followedOffset: не уходит в минус и не за maxOffset")
    func followedClamps() {
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 50, viewportHeight: 300, maxOffset: 1000) == 0)
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 5000, viewportHeight: 300, maxOffset: 1000) == 1000)
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 400, viewportHeight: 200, maxOffset: -5) == 0)
    }

    // MARK: - shouldReanchorFollowedContent

    @Test("shouldReanchorFollowedContent: закреплено + рост высоты → true")
    func reanchorWhenPinnedAndGrowth() {
        #expect(ChatScrollMath.shouldReanchorFollowedContent(wasPinned: true, oldMaxOffset: 100, newMaxOffset: 120))
    }

    @Test("shouldReanchorFollowedContent: не закреплено → false")
    func noReanchorWhenNotPinned() {
        #expect(!ChatScrollMath.shouldReanchorFollowedContent(wasPinned: false, oldMaxOffset: 100, newMaxOffset: 120))
    }

    @Test("shouldReanchorFollowedContent: изменение ≤1 → false")
    func noReanchorWhenStable() {
        #expect(!ChatScrollMath.shouldReanchorFollowedContent(wasPinned: true, oldMaxOffset: 100, newMaxOffset: 101))
        #expect(!ChatScrollMath.shouldReanchorFollowedContent(wasPinned: true, oldMaxOffset: 100, newMaxOffset: 99))
    }

    // MARK: - Snapshot

    @Test("Snapshot.empty — нули и atBottom/atTop")
    func emptySnapshot() {
        let e = ChatScrollBridge.Snapshot.empty
        #expect(e.offsetY == 0)
        #expect(e.maxOffsetY == 0)
        #expect(e.viewportHeight == 0)
        #expect(e.documentHeight == 0)
        #expect(e.isAtBottom)
        #expect(e.isAtTop)
    }

    @Test("Snapshot.json — полный словарь")
    func snapshotJSON() {
        let s = ChatScrollBridge.Snapshot(
            offsetY: 10, maxOffsetY: 500, viewportHeight: 300,
            documentHeight: 800, isAtBottom: false, isAtTop: true)
        let json = s.json
        #expect(json["offsetY"] as? Double == 10)
        #expect(json["maxOffsetY"] as? Double == 500)
        #expect(json["viewportHeight"] as? Double == 300)
        #expect(json["documentHeight"] as? Double == 800)
        #expect(json["isAtBottom"] as? Bool == false)
        #expect(json["isAtTop"] as? Bool == true)
    }
}
