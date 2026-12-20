import AppKit
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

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
        // Штатный сигнал геометрии (macOS 26) подключён к высоте вьюпорта:
        // без потребителя `chatViewportHeight` оставался 0 до первого
        // скролла — запас снизу был 36 pt вместо 20% (проверено живым
        // приложением). Preference-репорт остаётся для координат строк.
        let signals = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/ChatScrollSystemSignals.swift")
        #expect(source.contains("ChatScrollSystemSignals(viewportHeight: $chatViewportHeight)"))
        #expect(source.contains(".chatScrollSpaceReporter()"))
        #expect(signals.contains(".onScrollGeometryChange"))
        #expect(signals.contains("viewportHeight = newValue"))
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
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        // Иначе первый же снапшот новой сессии считал pin по нижней точке
        // старого чата и мог прокрутить новый чат в случайное место.
        let change = try #require(source.range(of: "func handleSessionChange"))
        let tail = source[change.lowerBound...]
        #expect(tail.contains("latestContentBottom = 0"))
        #expect(tail.contains("chatRowFrames = [:]"))
        // Смена сессии — единственная точка, где чат едет к сообщению сам:
        // к последнему, двухфазно через jumpToTail (сначала материализовать
        // хвост, потом прижаться по живому документу).
        #expect(tail.contains("jumpToTail(proxy: proxy, animated: false)"))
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
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        // Авто-прикрепления нет, поэтому направление и timestamp колеса
        // никому не нужны: монитор остался ради счётчика диагностики.
        // C1 (2026-12-12): монитор отмечает жест пользователя над лентой
        // через мост; сам файл таймстемпов и направлений не хранит.
        #expect(source.contains("noteWheelEvent(event)"))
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

    @Test("Follow: сдвиг вверх хоть на миллиметр выключает, у низа — включает")
    func followingTailRule() {
        // Дошли до самого низа — follow включён (кнопки нет).
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 900, currentOffsetY: 1000, isAtBottom: true, wasFollowing: false))
        // Вверх на 1pt — выключен, даже если был включён.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 999, isAtBottom: false, wasFollowing: true))
        // Рост контента: offset тот же, до низа далеко — latch сохраняется.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 1000, isAtBottom: false, wasFollowing: true))
        // Вниз, но не до низа, и follow был выключен — остаётся выключен.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 500, currentOffsetY: 800, isAtBottom: false, wasFollowing: false))
        // Микросдвиг вверх 0.3pt — шум, latch не трогаем.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 999.7, isAtBottom: false, wasFollowing: true))
        // F-MV-1: у самого низа offset может уменьшиться (переключение в чат
        // короче прошлого, свёрнут высокий спойлер, prune-кламп) — это не
        // «пользователь поскроллил вверх»: follow остаётся включён.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 9000, currentOffsetY: 0, isAtBottom: true, wasFollowing: true))
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 800, isAtBottom: true, wasFollowing: true))
    }

    @Test("Follow: кумулятивный уход вверх мелкими шагами выключает (якорь у низа)")
    func followingTailCumulativeUp() {
        // Трекпад/колесо шлёт много мелких снапшотов: шаг 0.3pt ниже порога
        // 0.5, но суммарно пользователь ушёл вверх от низа на 3pt — follow
        // обязан выключиться (директива владельца: хоть чуть-чуть вверх).
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 999.7, currentOffsetY: 999.4, isAtBottom: false,
            wasFollowing: true, isUserScrolling: true,
            anchorOffsetY: 1000, backingScale: 2))
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 998, currentOffsetY: 997, isAtBottom: false,
            wasFollowing: true, isUserScrolling: true,
            anchorOffsetY: 1000, backingScale: 2))
        // Тот же кумулятивный уход без жеста пользователя, но документ не
        // сжался (S11): тоже уход от низа — follow выключен.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 999.7, currentOffsetY: 999.4, isAtBottom: false,
            wasFollowing: true, isUserScrolling: false,
            previousMaxOffsetY: 1000, currentMaxOffsetY: 1000,
            anchorOffsetY: 1000, backingScale: 2))
        // Кумулятивный уход при сжавшемся документе без жеста — кламп
        // раскладки, latch не трогаем (S11/C1).
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 999.7, currentOffsetY: 999.4, isAtBottom: false,
            wasFollowing: true, isUserScrolling: false,
            previousMaxOffsetY: 1000, currentMaxOffsetY: 800,
            anchorOffsetY: 1000, backingScale: 2))
        // У самого якоря (offset не ушёл) — follow остаётся включён.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 1000, isAtBottom: false,
            wasFollowing: true, isUserScrolling: true,
            anchorOffsetY: 1000, backingScale: 2))
    }

    @Test("Один физический пиксель вверх отключает follow при scale 1 и Retina")
    func oneBackingPixelReleasesFollow() {
        for scale: CGFloat in [1, 2] {
            let pixel = 1 / scale
            let before: CGFloat = 1000
            let reading = before - pixel
            let noise = before - pixel / 2
            #expect(ChatScrollLogic.isAtPhysicalBottom(offsetY: noise, maxOffsetY: before, backingScale: scale))
            #expect(!ChatScrollLogic.isAtPhysicalBottom(offsetY: reading, maxOffsetY: before, backingScale: scale))
            #expect(!ChatScrollLogic.followingTail(
                previousOffsetY: before, currentOffsetY: reading, isAtBottom: false,
                wasFollowing: true, isUserScrolling: false, previousMaxOffsetY: before,
                currentMaxOffsetY: before + 80, anchorOffsetY: before, backingScale: scale))
            #expect(ChatScrollLogic.followingTail(
                previousOffsetY: before, currentOffsetY: noise, isAtBottom: true,
                wasFollowing: true, isUserScrolling: false, previousMaxOffsetY: before,
                currentMaxOffsetY: before, anchorOffsetY: before, backingScale: scale))
            #expect(!ChatScrollLogic.followingTail(
                previousOffsetY: before - 40, currentOffsetY: reading, isAtBottom: false,
                wasFollowing: false, isUserScrolling: true, previousMaxOffsetY: before,
                currentMaxOffsetY: before, backingScale: scale))
        }
    }

    @Test("AppKit: заметный шаг вверх до следующей переразметки отнимает право прижать ленту")
    func nativeOnePixelReadingPositionSurvivesChunkAndClamp() throws {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 1300))
        scroll.documentView = document
        let clip = scroll.contentView
        let bridge = ChatScrollBridge.shared  // snapshot(for:) reads only the supplied fixture
        clip.scroll(to: NSPoint(x: 0, y: 1000))
        let bottom = bridge.snapshot(for: scroll)
        #expect(bottom.offsetY == bottom.maxOffsetY)

        clip.scroll(to: NSPoint(x: 0, y: bottom.offsetY - 1))
        let reading = bridge.snapshot(for: scroll)
        #expect(bottom.offsetY - reading.offsetY == 1)
        // Между двумя снапшотами кадр документа вырос, как при отрисовке
        // следующего SSE-чанка. Поздний bounds callback пока не нужен.
        document.setFrameSize(NSSize(width: 520, height: 1380))
        let grown = bridge.snapshot(for: scroll)
        let follows = ChatScrollLogic.followingTail(
            previousOffsetY: bottom.offsetY, currentOffsetY: grown.offsetY,
            isAtBottom: ChatScrollLogic.isAtPhysicalBottom(
                offsetY: grown.offsetY, maxOffsetY: grown.maxOffsetY, backingScale: 1),
            wasFollowing: true, isUserScrolling: false, previousMaxOffsetY: bottom.maxOffsetY,
            currentMaxOffsetY: grown.maxOffsetY, anchorOffsetY: bottom.offsetY, backingScale: 1)
        #expect(!follows)
        #expect(!ChatScrollLogic.shouldPinToBottom(
            isFollowing: follows, offsetY: grown.offsetY, maxOffsetY: grown.maxOffsetY, backingScale: 1))
        #expect(grown.offsetY == reading.offsetY)

        document.setFrameSize(NSSize(width: 520, height: 1280))
        let layoutMaximum = bridge.snapshot(for: scroll).maxOffsetY
        clip.scroll(to: NSPoint(x: 0, y: min(reading.offsetY, layoutMaximum)))
        let clamped = bridge.snapshot(for: scroll)
        #expect(clamped.offsetY == clamped.maxOffsetY)
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: reading.offsetY, currentOffsetY: clamped.offsetY, isAtBottom: true,
            wasFollowing: false, isUserScrolling: false, previousMaxOffsetY: grown.maxOffsetY,
            currentMaxOffsetY: clamped.maxOffsetY, backingScale: 1))
    }

    @Test("AppKit: чанк → прижатие → пиксель вверх → чанк до уведомления")
    func backToBackGrowthDoesNotIgnoreOnePhysicalPixel() {
        _ = NSApplication.shared
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 1300))
        scroll.documentView = document
        let clip = scroll.contentView
        let bridge = ChatScrollBridge.shared
        let tracking = ChatScrollTracking()
        clip.scroll(to: NSPoint(x: 0, y: 1000))
        tracking.rememberLiveTail(bridge.snapshot(for: scroll), backingScale: 1)

        var pinCount = 0
        let pin: () -> ChatScrollBridge.Snapshot = {
            pinCount += 1
            clip.scroll(to: NSPoint(x: 0, y: bridge.snapshot(for: scroll).maxOffsetY))
            return bridge.snapshot(for: scroll)
        }
        document.setFrameSize(NSSize(width: 520, height: 1380))
        tracking.followLiveTailIfAllowed(bridge.snapshot(for: scroll), wasFollowing: true, backingScale: 1, pin: pin)
        let newBottom = bridge.snapshot(for: scroll)
        #expect(pinCount == 1)
        #expect(newBottom.offsetY == newBottom.maxOffsetY)
        #expect(tracking.followAnchorOffsetY == newBottom.offsetY)

        clip.scroll(to: NSPoint(x: 0, y: newBottom.offsetY - 1))
        let reading = bridge.snapshot(for: scroll)
        document.setFrameSize(NSSize(width: 520, height: 1460))
        // Наблюдателя SwiftUI нет: видимый latch ещё true, но клип уже выше.
        tracking.followLiveTailIfAllowed(bridge.snapshot(for: scroll), wasFollowing: true, backingScale: 1, pin: pin)
        #expect(pinCount == 1)
        #expect(bridge.snapshot(for: scroll).offsetY == reading.offsetY)
        #expect(tracking.releasedByLiveOffset)
    }

    @Test("Поток и переразметка проходят через предохранитель перед прижатием")
    func nativePinCallSitesUseLivePositionGate() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        let gate = try #require(source.range(of: "package func followTailOnContentGrowth()"))
        let next = try #require(source.range(of: "package func handleUserRowFrames"))
        let automaticPin = source[gate.lowerBound..<next.lowerBound]
        let check = try #require(automaticPin.range(of: "scrollTracking.followLiveTailIfAllowed("))
        let pin = try #require(automaticPin.range(of: "pinToBottom()"))
        #expect(check.lowerBound < pin.lowerBound)
        #expect(automaticPin.contains("bridge.currentSnapshot()"))
        #expect(automaticPin.contains("backingScale: bridge.scrollBackingScale"))
        let drift = try #require(source.range(of: "if ChatScrollLogic.shouldRepinAfterLayoutDrift("))
        #expect(source[drift.lowerBound...].prefix(600).contains("followTailOnContentGrowth()"))
    }

    @Test("Автоприжатие к низу: только при включённом latch и не у самого низа (owner 2026-12-12)")
    func shouldPinToBottomRule() {
        // Latch включён (кнопки «вниз» нет), контент вырос — тянемся к низу.
        #expect(ChatScrollLogic.shouldPinToBottom(isFollowing: true, offsetY: 800, maxOffsetY: 1000))
        // Уже у низа — дёргать нечего.
        #expect(!ChatScrollLogic.shouldPinToBottom(isFollowing: true, offsetY: 1000, maxOffsetY: 1000))
        #expect(ChatScrollLogic.shouldPinToBottom(isFollowing: true, offsetY: 999, maxOffsetY: 1000))
        #expect(!ChatScrollLogic.shouldPinToBottom(isFollowing: true, offsetY: 999.6, maxOffsetY: 1000))
        // Перелёт за низ (scrollTo по оценке + сжавшийся документ) — это
        // пустой экран, а не «уже внизу»: прижимать обязательно (S1).
        #expect(ChatScrollLogic.shouldPinToBottom(isFollowing: true, offsetY: 1200, maxOffsetY: 1000))
        // Latch выключен (кнопка видна, читатель наверху) — лента не тянется.
        #expect(!ChatScrollLogic.shouldPinToBottom(isFollowing: false, offsetY: 0, maxOffsetY: 1000))
        #expect(!ChatScrollLogic.shouldPinToBottom(isFollowing: false, offsetY: 800, maxOffsetY: 1000))
    }

    @Test("jumpToTail повторно материализует последнюю строку после раскладки (S1)")
    func jumpToTailRematerializesTail() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        guard let start = source.range(of: "func jumpToTail"),
              let end = source.range(of: "func releaseTailFollow") else {
            Issue.record("jumpToTail/releaseTailFollow не найдены")
            return
        }
        let jump = String(source[start.lowerBound..<end.lowerBound])
        // Отложенная фаза обязана звать scrollTo заново, а не только pin:
        // pin по оценённой высоте оставлял вьюпорт в пустоте.
        #expect(jump.contains("asyncAfter"))
        #expect(jump.contains("scrollToTail()"))
        #expect(jump.contains("pinToBottom()"))
        #expect(jump.contains("isUserScrolling()"))
    }

    @Test("Eager-стек ленты: короткая сессия — да, длинная — нет (S1b)")
    func eagerFeedStackRule() {
        #expect(ChatScrollLogic.usesEagerFeedStack(totalMessageCount: 0))
        #expect(ChatScrollLogic.usesEagerFeedStack(totalMessageCount: 50))
        #expect(ChatScrollLogic.usesEagerFeedStack(
            totalMessageCount: ChatScrollLogic.eagerFeedLimit))
        #expect(!ChatScrollLogic.usesEagerFeedStack(
            totalMessageCount: ChatScrollLogic.eagerFeedLimit + 1))
        // Среднее окно (неизвестный итог) — консервативно ленивый стек.
        #expect(!ChatScrollLogic.usesEagerFeedStack(totalMessageCount: .max))
        #expect(ChatScrollLogic.eagerFeedLimit >= 100)
        #expect(ChatScrollLogic.eagerFeedLimit <= 400)
    }

    @Test("Лента выбирает стек по сессии целиком, без вложенности (S1b)")
    func feedStackChosenPerSession() throws {
        let body = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Body.swift")
        guard let start = body.range(of: "func chatFeedStack"),
              let end = body.range(of: "func chatScrollObservers") else {
            Issue.record("chatFeedStack/chatScrollObservers не найдены")
            return
        }
        let stack = String(body[start.lowerBound..<end.lowerBound])
        // Один стек на сессию: eager VStack для коротких, ленивый для
        // длинных. Вложенный LazyVStack в VStack на живой проверке раздувал
        // высоту документа и накладывал строки — такой конструкции нет.
        // A2: решение замораживается в MessageStore на время показа чата.
        #expect(stack.contains("messageStore.visibleUsesEagerFeedStack"))
        #expect(stack.contains("VStack(spacing: 16)"))
        #expect(stack.contains("LazyVStack(spacing: 16)"))
        #expect(stack.contains("func feedContent"))
        #expect(!stack.contains("dropLast(tailCount)"))
        #expect(!stack.contains("suffix(tailCount)"))
    }

    @Test("Диагностический wheel API использует ту же карту направления")
    func postWheelUsesDirectionHelper() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/ChatScrollBridge+API.swift")
        #expect(source.contains("ChatScrollLogic.wheelEventDelta("))
        #expect(!source.contains("direction == \"up\" ? abs(pixels) : -abs(pixels)"))
    }

    @Test("Автоследование: follow только через latch, записи offset — пагинация и докрутка")
    func chatFollowLatchContract() throws {
        // Правило владельца (2026-12-12): пока кнопки «вниз» нет (latch
        // включён), рост контента прижимает ленту к низу; как только читатель
        // ушёл вверх и кнопка появилась — лента сама больше не тянется.
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        #expect(source.contains("ChatScrollLogic.followingTail("))
        #expect(!source.contains("func followTailIfNeeded"))
        // Директива владельца (2026-12-11): ни компенсация пагинации, ни
        // follow-подтяжка не пишут offset — записей setOffset в файле нет.
        let writes = source.components(separatedBy: "ChatScrollBridge.shared.setOffset(").count - 1
        #expect(writes == 0)
        #expect(!source.contains("ChatPaginationLogic.preservedOffset("))
        // Директива владельца (2026-12-12): пагинация убрана совсем — якоря
        // подгрузки больше нет, скролл ничего не догружает и не компенсирует.
        #expect(!source.contains("pendingPaginationAnchor"))
        #expect(!source.contains("loadOlderMessages("))
        #expect(!source.contains("loadNewerMessages("))
        // F-MV-13: чёрный список старых БЕЗУСЛОВНЫХ авто-хелперов. Условный
        // pinToBottom за latch-гейтом — обязателен (см. проверки ниже).
        for forbidden in ["followLatestContent", "autoScrollIfPinned",
                          "settleAtBottom", "shouldFollowContent"] {
            #expect(!source.contains(forbidden), "запрещённый авто-хелпер: \(forbidden)")
        }
        #expect(source.contains("func followTailOnContentGrowth()"))
        #expect(source.contains("scrollTracking.followLiveTailIfAllowed("))
        #expect(source.contains("bridge.pinToBottom()"))
        // F-MV-1: смена сессии сбрасывает latch прошлого чата.
        #expect(source.contains("scrollTracking.lastOffsetY = 0"))
        #expect(source.contains("isChatBottomVisible = true"))
        // Owner 2026-12-11: кнопка «вниз» активирует follow и обновляет
        // активное (последнее user-)сообщение СРАЗУ, до скролла; иначе
        // транзит и поздняя компенсация пагинации откатывают вьюпорт
        // к 5-му сообщению из 9.
        #expect(source.contains("func activateTailFollow()"))
        // Двухфазный уход вниз (owner 2026-12-12): сначала scrollTo
        // материализует хвост, затем pinToBottom прижимает по живому документу.
        #expect(source.contains("func jumpToTail(proxy:"))
        #expect(source.contains("pinToBottom()"))
        let panel = try RepoRoot.chatPanelSourceText
        #expect(panel.contains("scrollToBottomOverlay(proxy:"))
        #expect(panel.contains("followTailOnContentGrowth()"))
        let paging = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Paging.swift")
        // Кнопка «вниз» живёт в Scroll и жёстко ведёт к низу полной истории;
        // в Paging остались только переходы навигатора по полной ленте.
        #expect(source.contains("activateTailFollow()"))
        #expect(!paging.contains("loadOlderMessages("))
        #expect(!paging.contains("jumpToLatest("))
        #expect(!paging.contains("proxy.scrollTo(anchorMessageID"))
    }

    @Test("Смена сессии и открытие чата — единственная авто-прокрутка, один переход")
    func onlySessionSwitchesMoveTheFeed() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        // Все переходы вниз (кнопка, открытие чата, смена сессии) идут через
        // jumpToTail (последняя строка + fallback-якорь); ещё одна точка —
        // явный фокус на сообщение из уведомления. Больше ничего:
        // асинхронная компенсация пагинации скролл не двигает, а догрузки
        // страниц больше нет (2026-12-12).
        let focus = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+MessageFocus.swift")
        let tailMoves = source.components(separatedBy: "proxy.scrollTo(").count - 1
        let focusMoves = focus.components(separatedBy: "proxy.scrollTo(").count - 1
        #expect(tailMoves == 2)
        #expect(focusMoves == 1)
    }


    /// - Input: снапшоты до и после сдвига вверх с размером документа.
    /// - Output: latch выключен при сдвиге без сжатия документа.
    /// - What: S11 — ползунок, клавиши и переход навигатора гасят
    ///   следование, даже если жест не распознан; кламп при сжатии — нет.
    /// - Dependencies: `ChatScrollLogic.followingTail`.
    @Test("Сдвиг вверх без сжатия документа выключает автопрокрутку (S11)")
    func upwardMoveWithoutShrinkReleasesFollow() {
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: false,
            wasFollowing: true, isUserScrolling: false,
            previousMaxOffsetY: 1000, currentMaxOffsetY: 1200))
        // Документ сжался (кламп раскладки) — следование остаётся.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: false,
            wasFollowing: true, isUserScrolling: false,
            previousMaxOffsetY: 1000, currentMaxOffsetY: 700))
        // Сжатие документа может принести низ к читаемой строке.
        // Это не возвращает автопрокрутку, даже во время инерции вверх.
        for gesture in [false, true] {
            #expect(!ChatScrollLogic.followingTail(
                previousOffsetY: 1000, currentOffsetY: 900, isAtBottom: true,
                wasFollowing: false, isUserScrolling: gesture,
                previousMaxOffsetY: 1000, currentMaxOffsetY: 900))
        }
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 700, currentOffsetY: 900, isAtBottom: true,
            wasFollowing: false, isUserScrolling: false,
            previousMaxOffsetY: 900, currentMaxOffsetY: 900))
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 700, currentOffsetY: 900, isAtBottom: true,
            wasFollowing: false, isUserScrolling: true,
            previousMaxOffsetY: 900, currentMaxOffsetY: 900))
    }

    /// - Input: трекер прокрутки с окном подавления.
    /// - Output: подавление активно до срока и снято после.
    /// - What: S11 — после перехода навигатора запоздавший снапшот не
    ///   включает следование обратно.
    /// - Dependencies: `ChatScrollTracking.isFollowSuppressed`.
    @Test("Окно подавления после программного ухода от низа (S11)")
    func followSuppressionWindow() {
        let tracking = ChatScrollTracking()
        let now = Date()
        #expect(!tracking.isFollowSuppressed(now: now))
        tracking.followSuppressedUntil = now.addingTimeInterval(0.8)
        #expect(tracking.isFollowSuppressed(now: now))
        #expect(!tracking.isFollowSuppressed(now: now.addingTimeInterval(1)))
    }

    @Test("Устаревший шаг открытия не завершает новый явный переход к низу")
    func explicitTailJumpOwnership() {
        let tracking = ChatScrollTracking()
        let first = tracking.beginTailJump()
        let newer = tracking.beginTailJump()
        tracking.finishTailJump(first)
        #expect(tracking.pendingTailJump == newer)
        tracking.finishTailJump(newer)
        #expect(tracking.pendingTailJump == nil)
    }

    /// - Input: исходники прокрутки чата.
    /// - Output: прыжок взводит grace-окно, пин — после scrollTo, сброс чистит окно.
    /// - What: S1c — программный settle прыжка не гасит latch, а уход
    ///   навигатором отменяет и окно, и отложенные прижатия.
    /// - Dependencies: `RepoRoot.sourceText`.
    @Test("jumpToTail: grace-окно и пин после применения scrollTo (S1c)")
    func jumpToTailGraceAndSettledPin() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        guard let start = source.range(of: "func jumpToTail"),
              let end = source.range(of: "func releaseTailFollow") else {
            Issue.record("jumpToTail/releaseTailFollow не найдены")
            return
        }
        let jump = String(source[start.lowerBound..<end.lowerBound])
        #expect(jump.contains("scrollTracking.beginTailJump()"))
        #expect(jump.contains("scrollTracking.pendingTailJump == jump"))
        #expect(jump.contains("scrollTracking.finishTailJump(jump)"))
        #expect(jump.contains("isFollowSuppressed"))
        #expect(jump.contains("bridge.lastUserScrollAt == nil"))
        guard let releaseStart = source.range(of: "func releaseTailFollow"),
              let releaseEnd = source.range(of: "func followTailOnContentGrowth") else {
            Issue.record("releaseTailFollow/followTailOnContentGrowth не найдены")
            return
        }
        let release = String(source[releaseStart.lowerBound..<releaseEnd.lowerBound])
        #expect(release.contains("pendingTailJump = nil"))
    }

    /// - Input: исходники навигатора и прокрутки.
    /// - Output: переход навигатора сначала выключает следование.
    /// - What: S11 — клик в навигаторе не возвращает ленту в конец.
    /// - Dependencies: `RepoRoot.sourceText`.
    @Test("Клик в навигаторе выключает следование до подгрузки (S11)")
    func navigatorJumpReleasesFollowFirst() throws {
        let paging = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Paging.swift")
        let jump = try #require(paging.range(of: "func jumpToNavigatorMessage("))
        let tail = paging[jump.upperBound...]
        let release = try #require(tail.range(of: "releaseTailFollow()"))
        let seek = try #require(tail.range(of: "seekMessage("))
        #expect(release.lowerBound < seek.lowerBound)
        let scroll = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        #expect(scroll.contains("!scrollTracking.isFollowSuppressed()"))
    }
}
