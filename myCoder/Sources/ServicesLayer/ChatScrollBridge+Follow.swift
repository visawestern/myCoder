import AppKit
import Foundation

import MyCoderCore
import MyCoderStorage
/// Приёмник AppKit-уведомлений для моста скролла (C2, 2026-12-12).
///
/// Селекторный наблюдатель вызывается синхронно на потоке, который
/// отправил уведомление (главный, AppKit-раскладка). Так прижатие к низу
/// при росте документа происходит в том же проходе раскладки, без кадра
/// с уехавшим низом.
@MainActor
package final class ChatScrollNotificationSink: NSObject {
    private let handler: @MainActor (Notification.Name) -> Void

    /// - Input: `handler` — что делать с именем пришедшего уведомления.
    /// - Output: приёмник, который регистрируется в `NotificationCenter`.
    /// - What: хранит обработчик для селекторного наблюдателя.
    /// - Dependencies: нет.
    package init(handler: @escaping @MainActor (Notification.Name) -> Void) {
        self.handler = handler
        super.init()
    }

    /// - Input: уведомление AppKit.
    /// - Output: нет.
    /// - What: передаёт имя уведомления обработчику моста.
    /// - Dependencies: `handler`.
    @objc package func receive(_ notification: Notification) {
        handler(notification.name)
    }
}

extension ChatScrollBridge {
    /// - Input: скролл-вью ленты.
    /// - Output: нет.
    /// - What: подписывает мост на изменения кадра документа и вьюпорта
    ///   (C2) и на начало/конец live-scroll (C1). Прежняя подписка
    ///   снимается, поэтому вызов безопасно повторять.
    /// - Dependencies: `ChatScrollNotificationSink`, `NotificationCenter`.
    package func observeFollowSignals(of scrollView: NSScrollView) {
        guard passiveSceneID == nil || passiveBoundScrollView === scrollView else { return }
        stopObservingFollowSignals()
        let observedBinding = bindingEpoch
        let observedFollow = followSignalEpoch
        let directUnbound = self.scrollView == nil
        let scrollIdentity = ObjectIdentifier(scrollView)
        let clipIdentity = ObjectIdentifier(scrollView.contentView)
        let sink = ChatScrollNotificationSink { [weak self] name in
            guard let self, self.followSignalEpoch == observedFollow else { return }
            if directUnbound {
                guard self.bindingEpoch == observedBinding, self.scrollView == nil else { return }
            } else {
                guard self.isCurrentNativeBinding(epoch: observedBinding,
                    scroll: scrollIdentity, clip: clipIdentity) else { return }
            }
            self.handleFollowSignal(name)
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
    package func stopObservingFollowSignals() {
        followSignalEpoch = UUID()
        if let notificationSink {
            NotificationCenter.default.removeObserver(notificationSink)
        }
        notificationSink = nil
        observedDocumentView = nil
        isLiveScrolling = false
        userScrollOrigin = nil
        userScrollTowardTail = nil
        userScrollInputVersion &+= 1
        userScrollArrival = nil
        userScrollGeometryChanged = false
    }

    /// - Input: имя уведомления AppKit.
    /// - Output: нет.
    /// - What: live-scroll — флаг жеста пользователя; изменение кадра
    ///   документа или вьюпорта — синхронный вызов `onGeometryChange`.
    /// - Dependencies: `isLiveScrolling`, `onGeometryChange`.
    package func handleFollowSignal(_ name: Notification.Name) {
        guard passiveSceneID == nil || passiveBoundScrollView != nil else { return }
        if name == NSScrollView.willStartLiveScrollNotification {
            isLiveScrolling = true
            noteUserScrollIntent()
        } else if name == NSScrollView.didEndLiveScrollNotification {
            isLiveScrolling = false
            lastUserScrollAt = Date()
        } else {
            if let origin = userScrollOrigin, let scrollView = passiveBoundScrollView {
                let current = snapshot(for: scrollView)
                if origin.viewportHeight != current.viewportHeight
                    || origin.documentHeight != current.documentHeight {
                    userScrollGeometryChanged = true
                }
            }
            if compensatePrependIfNeeded(name) { return }
            onGeometryChange?()
        }
    }

    /// Запомнить положение ленты перед вставкой строк СВЕРХУ.
    ///
    /// - Input: нет (текущий scroll view моста).
    /// - Output: нет — `prependAnchor` взведён на 0,3 с.
    /// - What: W1, как в мессенджере: старая страница вставляется над
    ///   вьюпортом, а видимые строки остаются на месте. Вызывается прямо
    ///   перед мутацией ленты, в том же проходе главного потока.
    /// - Dependencies: `scrollView`, `ChatPrependAnchor`.
    package func armPrependAnchor(rowFrames: [String: CGRect] = [:], now: Date = Date()) {
        guard let scrollView = passiveBoundScrollView, let mapping = ChatScrollPrependMapping(scrollView: scrollView) else { return }
        _ = armLegacyPrependAnchor(rowFrames: rowFrames, expectedMapping: mapping, now: now)
    }

    /// Снять якоря вставки сверху.
    ///
    /// - Input: нет.
    /// - Output: нет — `prependAnchor`, `prependRowAnchor` сброшены.
    /// - What: A3 (ревью 2026-12-13): программный переход (навигатор, фокус,
    ///   кнопка «вниз», смена чата) владеет вьюпортом. Якорь подгрузки,
    ///   взведённый до перехода, жил ещё 0,3–0,6 с и на каждом кадре стрима
    ///   возвращал ленту к строке, видимой ДО клика.
    /// - Dependencies: нет.
    package func disarmPrependAnchors() {
        prependAnchor = nil
        prependRowAnchor = nil
        prependCompensated = false
        prependOwner = nil
    }

    /// Добить положение видимой строки после вставки сверху.
    ///
    /// - Input: свежие кадры строк (content-пространство) из preference.
    /// - Output: true, если offset поправлен.
    /// - What: приём Telegram macOS (`TableView.saveVisible`): после
    ///   обновления ищется та же строка по id и offset ставится так, чтобы
    ///   она стояла на прежней высоте вьюпорта. Работает только после
    ///   компенсации по высоте и не во время жеста пользователя.
    /// - Dependencies: `prependRowAnchor`, `isUserScrolling`, `scrollView`.
    package func correctPrependRow(frames: [String: CGRect], now: Date = Date()) -> Bool {
        // A delayed preference callback from another panel must not correct
        // an explicitly owned reservation, even if it has the same row ID.
        guard prependOwner?.requiresOwnedRowCorrection != true else { return false }
        return correctLegacyPrependRow(frames: frames, now: now)
    }

    /// Сдвинуть offset на прирост высоты документа после вставки сверху.
    ///
    /// - Input: имя уведомления о смене кадра.
    /// - Output: true, если компенсация применена (прижатие к низу не нужно).
    /// - What: синхронно, внутри раскладки AppKit, до отрисовки — поэтому
    ///   видимая строка не дёргается. Якорь живёт 0,3 с: LazyVStack может
    ///   домерить вставленные строки вторым проходом, его прирост тоже
    ///   компенсируется.
    /// - Dependencies: `prependAnchor`, `ChatPrependAnchor.compensatedOffset`.
    package func compensatePrependIfNeeded(_ name: Notification.Name, now: Date = Date()) -> Bool {
        guard name == NSView.frameDidChangeNotification,
              var anchor = prependAnchor, hasCurrentLegacyPrepend() else { return false }
        guard now < anchor.expiresAt,
              let scrollView, let document = scrollView.documentView else {
            prependAnchor = nil
            return false
        }
        let height = document.frame.height
        let clip = scrollView.contentView
        guard let target = anchor.compensatedOffset(
            newDocumentHeight: height,
            currentOffsetY: clip.bounds.origin.y) else {
            return true
        }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
        anchor.documentHeight = height
        prependAnchor = anchor
        prependCompensated = true
        return true
    }
}

/// Положение ленты до вставки строк сверху (W1).
package struct ChatPrependAnchor: Equatable {
    package static let lifetime: TimeInterval = 0.3
    package var documentHeight: CGFloat
    package var expiresAt: Date

    package init(documentHeight: CGFloat, expiresAt: Date) {
        self.documentHeight = documentHeight
        self.expiresAt = expiresAt
    }

    /// Новый offset, при котором видимые строки остались на месте.
    ///
    /// - Input: высота документа после вставки, текущий offset.
    /// - Output: целевой offset или nil, если высота не менялась.
    /// - What: вставка сверху сдвигает всё видимое вниз ровно на прирост
    ///   высоты; тот же сдвиг offset возвращает картинку на место. Берётся
    ///   ТЕКУЩИЙ offset: жест колеса между проходами раскладки не теряется.
    /// - Dependencies: нет.
    package func compensatedOffset(newDocumentHeight: CGFloat, currentOffsetY: CGFloat) -> CGFloat? {
        let delta = newDocumentHeight - documentHeight
        guard abs(delta) > 0.5 else { return nil }
        return max(0, currentOffsetY + delta)
    }
}

/// Видимая строка до вставки сверху и её высота во вьюпорте (W1, по образцу
/// `TableView.saveVisible` из Telegram macOS).
package struct ChatPrependRowAnchor: Equatable {
    package static let lifetime: TimeInterval = 0.6
    package let id: String
    /// Верх строки относительно верха вьюпорта до вставки.
    package let viewportY: CGFloat
    package let expiresAt: Date

    package init(id: String, viewportY: CGFloat, expiresAt: Date) {
        self.id = id
        self.viewportY = viewportY
        self.expiresAt = expiresAt
    }

    /// - Input: кадры строк, offset и высота вьюпорта, момент.
    /// - Output: якорь по верхней видимой строке или nil.
    /// - What: выбирает строку, чей верх ближе всего к верху вьюпорта среди
    ///   пересекающих его; так якорь — то, что читатель видит первым.
    /// - Dependencies: нет.
    package static func topVisible(frames: [String: CGRect],
                           offsetY: CGFloat,
                           viewportHeight: CGFloat,
                           now: Date = Date()) -> ChatPrependRowAnchor? {
        let bottom = offsetY + viewportHeight
        let visible = frames.filter { $0.value.maxY > offsetY && $0.value.minY < bottom }
        guard let top = visible.min(by: { abs($0.value.minY - offsetY) < abs($1.value.minY - offsetY) }) else {
            return nil
        }
        return ChatPrependRowAnchor(id: top.key,
                                    viewportY: top.value.minY - offsetY,
                                    expiresAt: now.addingTimeInterval(lifetime))
    }

    /// - Input: новый верх строки и текущий offset.
    /// - Output: offset, при котором строка на прежней высоте, или nil.
    /// - What: сдвиг меньше пикселя не трогаем — без дрожания.
    /// - Dependencies: нет.
    package func correctedOffset(rowMinY: CGFloat, currentOffsetY: CGFloat) -> CGFloat? {
        let target = max(0, rowMinY - viewportY)
        return abs(target - currentOffsetY) > 1 ? target : nil
    }
}
