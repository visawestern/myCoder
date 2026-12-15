import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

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

    @Test("isAtBottom: у самого низа; slack по умолчанию 0 (директива 2026-12-12)")
    func atBottomVariants() {
        // Slack по умолчанию — 0: строго у самого низа. Раньше дефолт был
        // положительным, и 499/500 считался «у низа» — после директивы
        // владельца («раскрытие спойлера не дёргает ленту вниз») дефолт 0.
        #expect(!ChatScrollMath.isAtBottom(offset: 499, maxOffset: 500))
        #expect(ChatScrollMath.isAtBottom(offset: 500, maxOffset: 500))
        #expect(ChatScrollMath.isAtBottom(offset: 499, maxOffset: 500, slack: 3))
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

    // MARK: - pinTarget / needsPin

    @Test("pinTarget: перелёт за низ клампится к реальному низу (белый экран)")
    func pinTargetClampsOverscroll() {
        // LazyVStack переоценил высоту стримящейся строки, scrollTo уехал за
        // низ, документ сжался — offset больше maxOffset. isAtBottom при этом
        // true, но вьюпорт стоит НИЖЕ контента (пустой экран).
        #expect(ChatScrollMath.pinTarget(offset: 87550, maxOffset: 80000) == 80000)
        #expect(ChatScrollMath.needsPin(offset: 87550, maxOffset: 80000))
        // Ровно на низу и в пределах slack — прижимать нечего.
        #expect(ChatScrollMath.pinTarget(offset: 80000, maxOffset: 80000) == nil)
        #expect(ChatScrollMath.pinTarget(offset: 79999, maxOffset: 80000) == nil)
        #expect(!ChatScrollMath.needsPin(offset: 79999, maxOffset: 80000))
        // Обычный скролл выше низа — цель всегда реальный низ.
        #expect(ChatScrollMath.pinTarget(offset: 100, maxOffset: 80000) == 80000)
        #expect(ChatScrollMath.needsPin(offset: 100, maxOffset: 80000))
        // Документ короче вьюпорта: перелёт клампится в 0, у нуля — no-op.
        #expect(ChatScrollMath.pinTarget(offset: 30, maxOffset: 0) == 0)
        #expect(ChatScrollMath.pinTarget(offset: 0, maxOffset: 0) == nil)
    }

    // MARK: - followedOffset

    @Test("followedOffset: низ последнего сообщения на линии 80%")
    func followedKeepsReadingLine() {
        // низ = 400, вьюпорт 200 → 400 - 0.8*200 = 240.
        let offset = ChatScrollMath.followedOffset(
            latestContentBottom: 400, viewportHeight: 200, maxOffset: 1000)
        #expect(offset == 240)
        // На экране низ текста стоит на 160 pt (80% от 200), снизу свободно 40 pt.
        let screenBottom = 400 - offset
        #expect(screenBottom == 160)
        #expect(200 - screenBottom == 40)
    }

    @Test("followedOffset: не уходит в минус и не за maxOffset")
    func followedClamps() {
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 50, viewportHeight: 300, maxOffset: 1000) == 0)
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 5000, viewportHeight: 300, maxOffset: 1000) == 1000)
        #expect(ChatScrollMath.followedOffset(latestContentBottom: 400, viewportHeight: 200, maxOffset: -5) == 0)
    }

    // MARK: - isFollowingLatest

    @Test("isFollowingLatest: линия 80% и настоящий низ — оба pinned")
    func followingLatestAtReadingLineAndTrueBottom() {
        // latest 2000, viewport 600 → линия 1520.
        #expect(ChatScrollMath.isFollowingLatest(
            offsetY: 1520, latestContentBottom: 2000, viewportHeight: 600, maxOffset: 1520))
        // Пользователь долистал до абсолютного низа (ниже линии) — всё ещё
        // следует за последним сообщением.
        #expect(ChatScrollMath.isFollowingLatest(
            offsetY: 1544, latestContentBottom: 2000, viewportHeight: 600, maxOffset: 1544))
        // Поднялся выше линии — уже читает историю.
        #expect(!ChatScrollMath.isFollowingLatest(
            offsetY: 1510, latestContentBottom: 2000, viewportHeight: 600, maxOffset: 1544))
    }

    @Test("isFollowingLatest: индикатор «Генерация…» под сообщением не снимает pin")
    func trailingIndicatorKeepsFollowing() {
        // Пока идёт стриминг, под последним сообщением есть индикатор (24 pt):
        // maxOffset = 1520 + 24, но followed-оффсет по-прежнему 1520.
        let maxOffset: CGFloat = 1544
        #expect(!ChatScrollMath.isAtBottom(offset: 1520, maxOffset: maxOffset, slack: 1))
        #expect(ChatScrollMath.isFollowingLatest(
            offsetY: 1520, latestContentBottom: 2000, viewportHeight: 600, maxOffset: maxOffset))
    }

    // MARK: - pin из живой геометрии (не устаревшего замера строки)

    @Test("pin из live-геометрии: читатель около верха документа не прижат")
    func livePinIgnoresStaleRowMeasurement() {
        // Длинный чат: документ 13818, вьюпорт 622.5 → maxOffset 13196.
        // LazyVStack разматериалила последнюю строку: последний ИЗВЕСТНЫЙ низ
        // строки (1112) — это 2-е сообщение, а не конец документа.
        let viewport: CGFloat = 622.5
        let maxOffset: CGFloat = 13196
        let documentHeight: CGFloat = 13818.5
        // Читатель сидит около второго сообщения (offset 614): устаревший
        // замер строки говорит «это низ последнего сообщения → прижат», и
        // чат стягивал читателя обратно (owner report 2026-12-03).
        #expect(ChatScrollMath.isFollowingLatest(
            offsetY: 614, latestContentBottom: 1112, viewportHeight: viewport, maxOffset: maxOffset))
        #expect(!ChatScrollMath.isFollowingDocumentBottom(
            offsetY: 600, documentHeight: documentHeight, viewportHeight: viewport, maxOffset: maxOffset))
        // У настоящего низа документа — прижат.
        #expect(ChatScrollMath.isFollowingDocumentBottom(
            offsetY: maxOffset, documentHeight: documentHeight, viewportHeight: viewport, maxOffset: maxOffset))
        // На линии 80% от низа документа — тоже прижат.
        #expect(ChatScrollMath.isFollowingDocumentBottom(
            offsetY: maxOffset - 1, documentHeight: documentHeight, viewportHeight: viewport, maxOffset: maxOffset))
    }

    @Test("followed-оффсет из высоты документа совпадает с настоящим низом")
    func documentBottomFollowEqualsRealBottom() {
        // Нижний запас — ровно 20% вьюпорта, поэтому followed-offset по высоте
        // документа равен maxOffset: индикатор «Генерация…» больше не создаёт
        // расхождения, по которому pin ложно снимался или ложно ставился.
        let viewport: CGFloat = 622.5
        let documentHeight: CGFloat = 13818.5
        let maxOffset = ChatScrollMath.maxOffset(contentHeight: documentHeight, viewportHeight: viewport)
        #expect(ChatScrollMath.followedOffset(
            documentHeight: documentHeight, viewportHeight: viewport, maxOffset: maxOffset) == maxOffset)
        // Хвост под сообщением (индикатор 24 pt) не должен тащить ниже низа.
        #expect(ChatScrollMath.followedOffset(
            documentHeight: documentHeight, viewportHeight: viewport, maxOffset: maxOffset) <= maxOffset)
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
