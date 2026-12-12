import AppKit
import Foundation

/// Приёмник AppKit-уведомлений для моста скролла (C2, 2026-12-12).
///
/// Селекторный наблюдатель вызывается синхронно на потоке, который
/// отправил уведомление (главный, AppKit-раскладка). Так прижатие к низу
/// при росте документа происходит в том же проходе раскладки, без кадра
/// с уехавшим низом.
@MainActor
final class ChatScrollNotificationSink: NSObject {
    private let handler: @MainActor (Notification.Name) -> Void

    /// - Input: `handler` — что делать с именем пришедшего уведомления.
    /// - Output: приёмник, который регистрируется в `NotificationCenter`.
    /// - What: хранит обработчик для селекторного наблюдателя.
    /// - Dependencies: нет.
    init(handler: @escaping @MainActor (Notification.Name) -> Void) {
        self.handler = handler
        super.init()
    }

    /// - Input: уведомление AppKit.
    /// - Output: нет.
    /// - What: передаёт имя уведомления обработчику моста.
    /// - Dependencies: `handler`.
    @objc func receive(_ notification: Notification) {
        handler(notification.name)
    }
}

extension ChatScrollBridge {
    /// Окно, в течение которого после жеста прокрутки offset считается
    /// сдвинутым пользователем (инерция трекпада приходит отдельными
    /// событиями колеса и продлевает окно).
    static let userScrollWindow: TimeInterval = 0.35

    /// - Input: момент проверки (по умолчанию сейчас).
    /// - Output: true, пока пользователь крутит ленту сам.
    /// - What: live-scroll AppKit или жест колеса/трекпада/API не старше
    ///   `userScrollWindow`. Только такой сдвиг вверх выключает следование
    ///   за низом; сдвиги раскладки LazyVStack его больше не гасят (C1).
    /// - Dependencies: `isLiveScrolling`, `lastUserScrollAt`.
    func isUserScrolling(now: Date = Date()) -> Bool {
        if isLiveScrolling { return true }
        guard let lastUserScrollAt else { return false }
        return now.timeIntervalSince(lastUserScrollAt) < Self.userScrollWindow
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отмечает намеренную прокрутку (команда API или жест).
    /// - Dependencies: `lastUserScrollAt`.
    func noteUserScrollIntent() {
        lastUserScrollAt = Date()
    }

    /// - Input: событие колеса из локального монитора приложения.
    /// - Output: нет.
    /// - What: считает событие для диагностики и, если указатель над
    ///   лентой чата, отмечает жест пользователя. Колесо над полем ввода
    ///   или боковой панелью ленту не трогает.
    /// - Dependencies: `noteWheelEvent()`, `isEventOverChat`.
    func noteWheelEvent(_ event: NSEvent) {
        noteWheelEvent()
        if isEventOverChat(event) {
            noteUserScrollIntent()
        }
    }

    /// - Input: событие мыши/колеса.
    /// - Output: true, если указатель внутри видимой области ленты.
    /// - What: трекпадные события приходят с `event.window == nil` —
    ///   тогда берётся текущая позиция мыши в окне ленты.
    /// - Dependencies: `scrollView`.
    func isEventOverChat(_ event: NSEvent) -> Bool {
        guard let scrollView, let window = scrollView.window else { return false }
        let windowPoint: NSPoint
        if let eventWindow = event.window {
            guard eventWindow === window else { return false }
            windowPoint = event.locationInWindow
        } else {
            windowPoint = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        }
        let local = scrollView.convert(windowPoint, from: nil)
        return scrollView.bounds.contains(local)
    }

    /// - Input: скролл-вью ленты.
    /// - Output: нет.
    /// - What: подписывает мост на изменения кадра документа и вьюпорта
    ///   (C2) и на начало/конец live-scroll (C1). Прежняя подписка
    ///   снимается, поэтому вызов безопасно повторять.
    /// - Dependencies: `ChatScrollNotificationSink`, `NotificationCenter`.
    func observeFollowSignals(of scrollView: NSScrollView) {
        stopObservingFollowSignals()
        let sink = ChatScrollNotificationSink { [weak self] name in
            self?.handleFollowSignal(name)
        }
        notificationSink = sink
        let center = NotificationCenter.default
        let selector = #selector(ChatScrollNotificationSink.receive(_:))
        let clip = scrollView.contentView
        clip.postsFrameChangedNotifications = true
        center.addObserver(sink, selector: selector,
                           name: NSView.frameDidChangeNotification, object: clip)
        if let document = scrollView.documentView {
            document.postsFrameChangedNotifications = true
            center.addObserver(sink, selector: selector,
                               name: NSView.frameDidChangeNotification, object: document)
        }
        observedDocumentView = scrollView.documentView
        center.addObserver(sink, selector: selector,
                           name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        center.addObserver(sink, selector: selector,
                           name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимает подписки приёмника и сбрасывает live-scroll.
    /// - Dependencies: `notificationSink`.
    func stopObservingFollowSignals() {
        if let notificationSink {
            NotificationCenter.default.removeObserver(notificationSink)
        }
        notificationSink = nil
        observedDocumentView = nil
        isLiveScrolling = false
    }

    /// - Input: имя уведомления AppKit.
    /// - Output: нет.
    /// - What: live-scroll — флаг жеста пользователя; изменение кадра
    ///   документа или вьюпорта — синхронный вызов `onGeometryChange`.
    /// - Dependencies: `isLiveScrolling`, `onGeometryChange`.
    func handleFollowSignal(_ name: Notification.Name) {
        if name == NSScrollView.willStartLiveScrollNotification {
            isLiveScrolling = true
            noteUserScrollIntent()
        } else if name == NSScrollView.didEndLiveScrollNotification {
            isLiveScrolling = false
            noteUserScrollIntent()
        } else {
            onGeometryChange?()
        }
    }
}
