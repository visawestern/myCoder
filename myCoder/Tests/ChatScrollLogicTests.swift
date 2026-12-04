import Foundation
import Testing
@testable import myCoder

@MainActor
@Suite("ChatScrollLogic — нижняя видимость и отступ")
struct ChatScrollLogicTests {

    @Test("Нижний запас 20% вьюпорта держит текст на линии 80%")
    func bottomReadingCushionIsTwentyPercent() {
        #expect(ChatScrollLogic.readingLineRatio == 0.8)
        #expect(abs(ChatScrollLogic.bottomReadingCushion(viewportHeight: 600) - 120) < 0.001)
        #expect(ChatScrollLogic.bottomReadingCushion(viewportHeight: 0) == 0)
    }

    @Test("Высота вьюпорта измеряется на раскладке, а не ждёт скролл-события")
    func viewportHeightIsMeasuredOnLayout() throws {
        let source = try RepoRoot.chatPanelSourceText
        // Preference уже создаётся `chatScrollSpaceReporter`, но без
        // потребителя `chatViewportHeight` оставался 0 до первого скролла —
        // запас снизу был 36 pt вместо 20% (проверено живым приложением).
        #expect(source.contains(".onPreferenceChange(ChatViewportFrameKey.self)"))
        #expect(source.contains("chatViewportHeight = frame.height"))
        #expect(source.contains("ChatScrollLogic.bottomContentPadding("))
    }

    @Test("bottomContentInset — минимальный зазор, но не добавка к 20%")
    func bottomInsetIsFloorNotExtra() {
        #expect(ChatScrollLogic.bottomContentInset == 20)
        // 600 pt: ровно 20% (120), а не 120 + 36.
        #expect(abs(ChatScrollLogic.bottomContentPadding(viewportHeight: 600) - 120) < 0.001)
        // Неизмеренный/крошечный вьюпорт: зазор не схлопывается в ноль.
        #expect(ChatScrollLogic.bottomContentPadding(viewportHeight: 0) == 20)
        #expect(ChatScrollLogic.bottomContentPadding(viewportHeight: 50) == 20)
    }

    @Test("Нижний padding совпадает с followed-offset: pinned не теряется")
    func bottomPaddingMakesReadingLineTheRealBottom() {
        let viewport: CGFloat = 600
        let latestBottom: CGFloat = 2_000
        let padding = ChatScrollLogic.bottomContentPadding(viewportHeight: viewport)
        let maxOffset = ChatScrollMath.maxOffset(
            contentHeight: latestBottom + padding,
            viewportHeight: viewport
        )
        let followed = ChatScrollMath.followedOffset(
            latestContentBottom: latestBottom,
            viewportHeight: viewport,
            maxOffset: maxOffset
        )
        // Иначе после первого чанка offset != maxOffset, isAtBottom == false,
        // и автоследование молча выключается.
        #expect(abs(followed - maxOffset) < 0.001)
    }

    @Test("Смена сессии сбрасывает замеры прошлого чата, а не тянет их за собой")
    func sessionChangeResetsMeasuredGeometry() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+Scroll.swift")
        // Иначе первый же снапшот новой сессии считал pin по нижней точке
        // старого чата и мог прокрутить новый чат в случайное место.
        let change = try #require(source.range(of: "func handleSessionChange"))
        let tail = source[change.lowerBound...]
        #expect(tail.contains("latestContentBottom = 0"))
        #expect(tail.contains("chatRowFrames = [:]"))
        // Смена сессии — единственная точка, где чат едет к сообщению сам:
        // к последнему. Ровно один переход, без цикла «доведения до низа».
        #expect(tail.contains("proxy.scrollTo(ChatScrollLogic.bottomAnchorID"))
    }

    @Test("Сентинел внутри вьюпорта — видим")
    func sentinelInsideViewportIsVisible() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let bottom = CGRect(x: 0, y: 590, width: 800, height: 10)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: bottom, viewport: viewport) == true)
    }

    @Test("Сентинел под вьюпортом — не видим")
    func sentinelBelowViewportIsNotVisible() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let bottom = CGRect(x: 0, y: 700, width: 800, height: 10)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: bottom, viewport: viewport) == false)
    }

    @Test("Сентинел глубоко выше вьюпорта — не видим")
    func sentinelAboveViewportIsNotVisible() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let bottom = CGRect(x: 0, y: -500, width: 800, height: 10)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: bottom, viewport: viewport) == false)
    }

    @Test("Пустой вьюпорт или нулевая высота — nil (без скачков)")
    func unknownFramesYieldNil() {
        let viewport = CGRect.zero
        let bottom = CGRect(x: 0, y: 0, width: 800, height: 10)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: bottom, viewport: viewport) == nil)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: .zero, viewport: CGRect(x: 0, y: 0, width: 800, height: 600)) == nil)
    }

    @Test("Граница с допустимым допуском (1 pt) — видим")
    func toleranceEdgeIsVisible() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        let bottom = CGRect(x: 0, y: 601, width: 800, height: 1)
        #expect(ChatScrollLogic.bottomVisibility(bottomFrame: bottom, viewport: viewport) == true)
    }

    // MARK: - «Приклеенность» якоря (прокрутка нужна только при дрейфе)

    @Test("Якорь у нижней кромки вьюпорта — приклеен, прокрутка не нужна")
    func anchorGluedNearBottom() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(ChatScrollLogic.anchorIsGlued(
            bottomFrame: CGRect(x: 0, y: 596, width: 800, height: 4),
            viewport: viewport
        ))
        #expect(ChatScrollLogic.anchorIsGlued(
            bottomFrame: CGRect(x: 0, y: 599, width: 800, height: 1),
            viewport: viewport
        ))
    }

    @Test("Якорь дрейфует ниже вьюпорта — нужна прокрутка")
    func anchorDriftedIsNotGlued() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(!ChatScrollLogic.anchorIsGlued(
            bottomFrame: CGRect(x: 0, y: 620, width: 800, height: 4),
            viewport: viewport
        ))
        #expect(!ChatScrollLogic.anchorIsGlued(
            bottomFrame: CGRect(x: 0, y: 590, width: 800, height: 1),
            viewport: viewport
        ))
    }

    @Test("Пустые фреймы — не приклеены (без действий)")
    func emptyFramesNotGlued() {
        let viewport = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(!ChatScrollLogic.anchorIsGlued(
            bottomFrame: .zero,
            viewport: viewport
        ))
        #expect(!ChatScrollLogic.anchorIsGlued(
            bottomFrame: CGRect(x: 0, y: 596, width: 800, height: 4),
            viewport: .zero
        ))
    }

    @Test("Направление колеса: вверх — отрицательная дельта, вниз — положительная")
    func wheelDirectionMatchesContentMovement() {
        // NSScrollView уменьшает offset при прокрутке вверх; NSEvent
        // присылает для этого отрицательную scrollingDeltaY. Старый код
        // считал наоборот, поэтому защита «читаю вверх» не включалась и
        // стриминг возвращал чат вниз (owner report 2026-12-03).
        #expect(ChatScrollLogic.wheelDirection(scrollingDeltaY: -12) == .up)
        #expect(ChatScrollLogic.wheelDirection(scrollingDeltaY: 12) == .down)
        #expect(ChatScrollLogic.wheelDirection(scrollingDeltaY: 0) == nil)
    }

    @Test("Монитор колеса только считает события, не двигает скролл")
    func wheelMonitorIsDiagnosticsOnly() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+Scroll.swift")
        // Авто-прикрепления нет, поэтому направление и timestamp колеса
        // никому не нужны: монитор остался ради счётчика диагностики.
        #expect(source.contains("noteWheelEvent()"))
        #expect(!source.contains("lastUserScrollAt = Date()"))
        #expect(!source.contains("lastUserWheelDirection"))
        // Окно события не обязательно keyWindow: трекпадные события приходят
        // с event.window == nil.
        #expect(!source.contains("NSApp.keyWindow === event.window"))
    }

    @Test("Событие колеса: вверх — отрицательный wheel1, вниз — положительный")
    func wheelEventDeltaMatchesDirection() {
        #expect(ChatScrollLogic.wheelEventDelta(direction: .up, pixels: 20) == -20)
        #expect(ChatScrollLogic.wheelEventDelta(direction: .down, pixels: 20) == 20)
        #expect(ChatScrollLogic.wheelEventDelta(direction: .up, pixels: -20) == -20)
    }

    @Test("Диагностический wheel API использует ту же карту направления")
    func postWheelUsesDirectionHelper() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Services/ChatScrollBridge+API.swift")
        #expect(source.contains("ChatScrollLogic.wheelEventDelta("))
        #expect(!source.contains("direction == \"up\" ? abs(pixels) : -abs(pixels)"))
    }

    @Test("В чате не осталось ни одного авто-следования")
    func chatHasNoAutoFollowPaths() throws {
        // owner directive 2026-12-03: «убери все прикрепления из чата».
        // Прокрутка двигается только к явно запрошенному сообщению, поэтому
        // ни один путь в файле не имеет права вызывать follow/pin/scrollBy.
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+Scroll.swift")
        let forbidden = [
            "followLatestContent",
            "autoScrollIfPinned",
            "settleAtBottom",
            "pinToBottom",
            "ChatScrollLogic.shouldFollowContent",
        ]
        for marker in forbidden {
            #expect(!source.contains(marker), "авто-прикрепление всё ещё есть: \(marker)")
        }
        // Единственная прямая запись offset'а — компенсация вставки старой
        // страницы: она СОХРАНЯЕТ позицию читателя, а не тащит к низу.
        let writes = source.components(separatedBy: "ChatScrollBridge.shared.setOffset(").count - 1
        #expect(writes == 1)
        #expect(source.contains("pendingPaginationAnchor"))
    }

    @Test("Смена сессии и открытие чата — единственная авто-прокрутка, один переход")
    func onlySessionSwitchesMoveTheFeed() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/Views/ChatPanelView+Scroll.swift")
        // Ровно две точки с одним scrollTo каждая: открытие чата и смена
        // сессии. Никаких повторов «довести до низа».
        let moves = source.components(separatedBy: "proxy.scrollTo(").count - 1
        // Низ документа: открытие чата и смена сессии. Плюс явный фокус на
        // сообщение из уведомления. Больше ничего.
        #expect(moves == 3)
    }

}
