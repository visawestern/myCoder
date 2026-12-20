import AppKit
import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Окно чата 2026-12-12 (C1, C2, C9): следование за низом гаснет только от
/// жеста пользователя, а рост документа прижимает ленту к низу сразу.
@MainActor
@Suite("Следование за низом — жест пользователя и сигналы геометрии", .serialized)
struct ChatFollowSignalsTests {

    private func makeScrollView(documentHeight: CGFloat = 3000) -> NSScrollView {
        _ = NSApplication.shared
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        scrollView.hasVerticalScroller = true
        scrollView.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: documentHeight))
        return scrollView
    }

    private func reset() {
        _ = NSApplication.shared
        let bridge = ChatScrollBridge.shared
        bridge.detach()
        bridge.onScroll = nil
        bridge.onGeometryChange = nil
        bridge.lastUserScrollAt = nil
    }

    @Test("Сдвиг вверх без жеста пользователя не гасит следование (C1)")
    func layoutShiftKeepsFollowing() {
        // LazyVStack домерил строки, offset поджался — это не пользователь.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: false,
            wasFollowing: true, isUserScrolling: false))
        // Тот же сдвиг рукой пользователя — следование выключено.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: false,
            wasFollowing: true, isUserScrolling: true))
        // Раскладка сама не возобновляет отключённое следование,
        // даже если после изменения геометрии маркер снова показывает низ.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: false,
            wasFollowing: false, isUserScrolling: false))
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 1000, currentOffsetY: 700, isAtBottom: true,
            wasFollowing: false, isUserScrolling: false))
        // Намеренный спуск до неподвижного низа возобновляет следование.
        #expect(ChatScrollLogic.followingTail(
            previousOffsetY: 699.5, currentOffsetY: 700, isAtBottom: true,
            wasFollowing: false, isUserScrolling: true,
            previousMaxOffsetY: 700, currentMaxOffsetY: 700, backingScale: 2))
        // При сдвиге самого низа на пиксель совпадение не доказывает возврат.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 699.5, currentOffsetY: 700, isAtBottom: true,
            wasFollowing: false, isUserScrolling: true,
            previousMaxOffsetY: 700.5, currentMaxOffsetY: 700, backingScale: 2))
        // Один физический пиксель вверх уже отключает следование на Retina.
        #expect(!ChatScrollLogic.followingTail(
            previousOffsetY: 700, currentOffsetY: 699.5, isAtBottom: false,
            wasFollowing: true, isUserScrolling: true, backingScale: 2))
    }

    @Test("Нативный возврат к низу сохраняется до отложенного снимка, пока читатель не двинулся вверх",
          arguments: [false, true])
    func nativeArrivalBeforeNextChunk(_ movedUp: Bool) throws {
        reset()
        defer { reset() }
        let bridge = ChatScrollBridge.shared
        let scroll = makeScrollView()
        let document = try #require(scroll.documentView)
        bridge.attach(from: document)
        let bottom = bridge.snapshot().maxOffsetY
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom - 80))
        bridge.noteUserScrollIntent(towardTail: true)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
        #expect(bridge.snapshot().offsetY == bottom)
        if movedUp {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: bottom - 1))
        }
        // recordSample() is queued on MainActor. Grow the document first.
        document.setFrameSize(NSSize(width: 400, height: 3400))
        let live = bridge.snapshot()
        #expect(live.maxOffsetY > bottom)
        let returned = bridge.consumeUserScrollOrigin(at: live)
        #expect((returned != nil) == !movedUp)
        #expect(bridge.consumeUserScrollOrigin(at: live) == nil)
    }

    @Test("Сжатие документа до текущей позиции без достижения низа жестом не включает follow")
    func clampDoesNotConfirmNativeArrival() throws {
        reset()
        defer { reset() }
        let bridge = ChatScrollBridge.shared
        let scroll = makeScrollView()
        let document = try #require(scroll.documentView)
        bridge.attach(from: document)
        bridge.noteUserScrollIntent(towardTail: true)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 700))
        document.setFrameSize(NSSize(width: 400, height: 700 + bridge.snapshot().viewportHeight))
        let live = bridge.snapshot()
        #expect(live.offsetY == live.maxOffsetY)
        #expect(bridge.consumeUserScrollOrigin(at: live) == nil)
    }

    @Test("Возврат к низу после сдвига раскладки — только без жеста пользователя (C2)")
    func repinAfterLayoutDrift() {
        #expect(ChatScrollLogic.shouldRepinAfterLayoutDrift(
            isFollowing: true, isUserScrolling: false, isAtBottom: false))
        #expect(!ChatScrollLogic.shouldRepinAfterLayoutDrift(
            isFollowing: true, isUserScrolling: true, isAtBottom: false))
        #expect(!ChatScrollLogic.shouldRepinAfterLayoutDrift(
            isFollowing: false, isUserScrolling: false, isAtBottom: false))
        #expect(!ChatScrollLogic.shouldRepinAfterLayoutDrift(
            isFollowing: true, isUserScrolling: false, isAtBottom: true))
    }

    @Test("Жест пользователя живёт userScrollWindow, live-scroll — до конца")
    func userScrollingWindow() {
        reset()
        let bridge = ChatScrollBridge.shared
        #expect(!bridge.isUserScrolling())
        bridge.noteUserScrollIntent()
        #expect(bridge.isUserScrolling())
        let later = Date().addingTimeInterval(ChatScrollBridge.userScrollWindow + 0.1)
        #expect(!bridge.isUserScrolling(now: later))
        bridge.handleFollowSignal(NSScrollView.willStartLiveScrollNotification)
        #expect(bridge.isUserScrolling(now: later))
        bridge.handleFollowSignal(NSScrollView.didEndLiveScrollNotification)
        #expect(!bridge.isUserScrolling(now: later))
        reset()
    }

    @Test("Изменение кадра документа и вьюпорта синхронно зовёт onGeometryChange (C2)")
    func geometryChangeIsReportedSynchronously() {
        reset()
        let scrollView = makeScrollView()
        ChatScrollBridge.shared.attach(from: scrollView.documentView!)
        var calls = 0
        ChatScrollBridge.shared.onGeometryChange = { calls += 1 }

        scrollView.documentView!.setFrameSize(NSSize(width: 400, height: 3400))
        #expect(calls >= 1)
        let afterDocument = calls
        scrollView.contentView.setFrameSize(NSSize(width: 400, height: 500))
        #expect(calls > afterDocument)

        reset()
        let afterDetach = calls
        scrollView.documentView!.setFrameSize(NSSize(width: 400, height: 3800))
        #expect(calls == afterDetach, "после detach подписка снята")
    }

    @Test("Заморозка активного сообщения навигатора истекает")
    func currentMessageFreezeExpires() {
        let tracking = ChatScrollTracking()
        #expect(!tracking.isCurrentMessageFrozen())
        tracking.currentMessageFrozenUntil = Date().addingTimeInterval(0.6)
        #expect(tracking.isCurrentMessageFrozen())
        #expect(!tracking.isCurrentMessageFrozen(now: Date().addingTimeInterval(1)))
    }

    @Test("Переходы навигатора и фокуса выключают следование (C9)")
    func programmaticJumpsReleaseFollow() throws {
        let scroll = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Scroll.swift")
        let paging = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Paging.swift")
        let panel = try RepoRoot.chatPanelSourceText
        #expect(scroll.contains("func releaseTailFollow()"))
        let focus = try #require(scroll.range(of: "func revealFocusedMessage"))
        #expect(scroll[focus.lowerBound...].prefix(400).contains("releaseTailFollow()"))
        let reveal = try #require(paging.range(of: "func revealNavigatorMessage"))
        #expect(paging[reveal.lowerBound...].prefix(600).contains("releaseTailFollow()"))
        #expect(panel.contains("ChatScrollBridge.shared.onGeometryChange = {"))
    }
}

extension ChatScrollBridgeInstanceTests {
    @Test("Команда API — намеренная прокрутка: отмечает жест пользователя (C1)")
    func apiScrollMarksUserIntent() {
        resetBridge()
        let window = makeWindow()
        let container = makeContainer(in: window)
        let chat = addScrollView(to: container,
                                 frame: NSRect(x: 0, y: 0, width: 400, height: 600),
                                 documentHeight: 3000)
        activate(window)
        defer { closeWindow(window) }

        ChatScrollBridge.shared.attach(from: chat.documentView!)
        ChatScrollBridge.shared.lastUserScrollAt = nil
        _ = ChatScrollBridge.shared.scrollBy(pixels: 100)
        #expect(ChatScrollBridge.shared.lastUserScrollAt != nil)
        resetBridge()
    }
}
