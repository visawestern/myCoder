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
    /// Окно, в течение которого после жеста прокрутки offset считается
    /// сдвинутым пользователем (инерция трекпада приходит отдельными
    /// событиями колеса и продлевает окно).
    package static let userScrollWindow: TimeInterval = 0.35

    /// - Input: момент проверки (по умолчанию сейчас).
    /// - Output: true, пока пользователь крутит ленту сам.
    /// - What: live-scroll AppKit или жест колеса/трекпада/API не старше
    ///   `userScrollWindow`. Только такой сдвиг вверх выключает следование
    ///   за низом; сдвиги раскладки LazyVStack его больше не гасят (C1).
    /// - Dependencies: `isLiveScrolling`, `lastUserScrollAt`.
    package func isUserScrolling(now: Date = Date()) -> Bool {
        if isLiveScrolling { return true }
        guard let lastUserScrollAt else { return false }
        return now.timeIntervalSince(lastUserScrollAt) < Self.userScrollWindow
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: отмечает намеренную прокрутку (команда API или жест).
    /// - Dependencies: `lastUserScrollAt`.
    package func noteUserScrollIntent() {
        captureUserScrollIntent(towardTail: nil)
    }

    /// - Input: направление явного движения, полученное до сдвига клипа.
    /// - Output: нет; геометрия жеста и его направление запомнены.
    /// - What: даёт отличить движение вниз от пассивной переразметки строк.
    /// - Dependencies: `captureUserScrollIntent`.
    package func noteUserScrollIntent(towardTail: Bool) {
        captureUserScrollIntent(towardTail: towardTail)
    }

    /// - Input: известное направление или общий сигнал фазы AppKit.
    /// - Output: нет; общий сигнал фазы не затирает начало текущего жеста.
    /// - What: хранит снимок до движения, даже если фаза SwiftUI придёт следом.
    /// - Dependencies: `userScrollOrigin`, `userScrollWindow`.
    private func captureUserScrollIntent(towardTail: Bool?) {
        let now = Date()
        let recent = lastUserScrollAt.map { now.timeIntervalSince($0) < Self.userScrollWindow } ?? false
        if towardTail != nil || !recent {
            userScrollInputVersion &+= 1
            userScrollOrigin = scrollView.map { snapshot(for: $0) }
            userScrollTowardTail = towardTail
            userScrollGeometryChanged = false
            userScrollArrival = nil
            if towardTail == true, let origin = userScrollOrigin, isAtInputTail(origin) {
                let version = userScrollInputVersion
                let binding = bindingEpoch
                userScrollArrival = (version, origin.offsetY)
                Task { @MainActor [weak self] in
                    guard let self, self.bindingEpoch == binding, self.userScrollInputVersion == version,
                          self.userScrollArrival?.version == version, let view = self.scrollView else { return }
                    self.onScroll?(self.snapshot(for: view))
                }
            }
        }
        lastUserScrollAt = now
    }

    /// - Input: снимок клипа, привязанного к текущему окну.
    /// - Output: true, если видимая позиция у реального физического низа.
    /// - What: использует тот же порог, что и автоматическая прокрутка.
    /// - Dependencies: `ChatScrollLogic.isAtPhysicalBottom`.
    private func isAtInputTail(_ snapshot: Snapshot) -> Bool {
        snapshot.viewportHeight > 0 && ChatScrollLogic.isAtPhysicalBottom(
            offsetY: snapshot.offsetY, maxOffsetY: snapshot.maxOffsetY, backingScale: scrollBackingScale)
    }

    /// - Input: синхронное уведомление о движении клипа.
    /// - Output: нет; зарезервировано первое допустимое возвращение жеста.
    /// - What: отделяет движение нативного клипа при той же раскладке от её клампа.
    /// - Dependencies: `userScrollOrigin`, `userScrollInputVersion`.
    package func captureNativeTailArrival() {
        guard isUserScrolling(), !userScrollGeometryChanged,
              userScrollTowardTail != false, let origin = userScrollOrigin, let scrollView else { return }
        let current = snapshot(for: scrollView)
        guard current.offsetY > origin.offsetY, current.viewportHeight == origin.viewportHeight,
              current.documentHeight == origin.documentHeight, isAtInputTail(current) else { return }
        userScrollArrival = (userScrollInputVersion, current.offsetY)
    }

    /// - Input: версия, запрошенный offset и два снимка той же команды.
    /// - Output: нет; зафиксировано явное достижение нового реального низа.
    /// - What: сама команда уже дошла до низа, даже если LazyVStack уточнил высоту.
    /// - Dependencies: `userScrollArrival`, `ChatScrollLogic.isAtPhysicalBottom`.
    package func confirmBottomCommand(
        _ version: UInt64, requestedOffset: CGFloat, before: Snapshot, after: Snapshot,
        in view: NSScrollView
    ) {
        guard self.scrollView === view, userScrollInputVersion == version,
              userScrollTowardTail == true, before.viewportHeight == after.viewportHeight,
              !isAtInputTail(before), ChatScrollLogic.isAtPhysicalBottom(
                offsetY: requestedOffset, maxOffsetY: before.maxOffsetY, backingScale: scrollBackingScale
              ), isAtInputTail(after) else { return }
        userScrollOrigin = before
        userScrollArrival = (version, after.offsetY)
    }

    /// - Input: снимок после нативного события, возможно уже с новым текстом.
    /// - Output: одноразовый подтверждённый снимок до намеренного движения вниз.
    /// - What: использует подтверждение текущего жеста, а не совпадение геометрии.
    /// - Dependencies: `userScrollOrigin`, `userScrollArrival`.
    package func consumeUserScrollOrigin(at snapshot: Snapshot) -> Snapshot? {
        guard let origin = userScrollOrigin, let arrival = userScrollArrival else { return nil }
        defer {
            userScrollOrigin = nil
            userScrollArrival = nil
        }
        guard isUserScrolling(), arrival.version == userScrollInputVersion,
              origin.viewportHeight == snapshot.viewportHeight else { return nil }
        // A delayed snapshot may find the clip still at the exact bottom
        // the reader reached, with one more chunk already below it.
        let grewAfterArrival = snapshot.maxOffsetY > arrival.offsetY && ChatScrollLogic.isAtPhysicalBottom(
            offsetY: snapshot.offsetY, maxOffsetY: arrival.offsetY, backingScale: scrollBackingScale)
        guard isAtInputTail(snapshot) || grewAfterArrival else { return nil }
        return origin
    }

    /// - Input: событие колеса из локального монитора приложения.
    /// - Output: нет.
    /// - What: считает событие для диагностики и, если указатель над
    ///   лентой чата, отмечает жест пользователя. Колесо над полем ввода
    ///   или боковой панелью ленту не трогает.
    /// - Dependencies: `noteWheelEvent()`, `isEventOverChat`.
    package func noteWheelEvent(_ event: NSEvent) {
        noteWheelEvent()
        if isEventOverChat(event) {
            if event.type == .scrollWheel, let direction = ChatScrollLogic.wheelDirection(scrollingDeltaY: event.scrollingDeltaY) {
                noteUserScrollIntent(towardTail: direction == .down)
            } else {
                noteUserScrollIntent()
            }
        }
    }

    /// Коды клавиш, которыми AppKit прокручивает `NSScrollView`: стрелки
    /// вверх/вниз, PageUp/PageDown, Home/End, пробел.
    package static let scrollKeyCodes: Set<UInt16> = [0x7E, 0x7D, 0x74, 0x79, 0x73, 0x77, 0x31]

    /// - Input: событие клавиатуры из локального монитора приложения.
    /// - Output: нет.
    /// - What: клавиша прокрутки при фокусе внутри ленты отмечается как
    ///   жест пользователя — как колесо. Набор в поле ввода ленту не трогает.
    /// - Dependencies: `scrollKeyCodes`, `isFocusInChat`, `noteUserScrollIntent`.
    package func noteKeyEvent(_ event: NSEvent) {
        guard Self.scrollKeyCodes.contains(event.keyCode), isFocusInChat(event) else { return }
        let towardTail = [0x7D, 0x79, 0x77].contains(event.keyCode)
            || (event.keyCode == 0x31 && !event.modifierFlags.contains(.shift))
        noteUserScrollIntent(towardTail: towardTail)
    }

    /// - Input: событие клавиатуры.
    /// - Output: true, если первый респондер окна — лента или её потомок.
    /// - What: клавиши прокрутки действуют на ленту только при её фокусе.
    /// - Dependencies: `scrollView`.
    package func isFocusInChat(_ event: NSEvent) -> Bool {
        guard let scrollView, let window = scrollView.window,
              event.window == nil || event.window === window,
              let responder = window.firstResponder as? NSView else { return false }
        return responder === scrollView || responder.isDescendant(of: scrollView)
    }

    /// - Input: событие мыши/колеса.
    /// - Output: true, если указатель внутри видимой области ленты.
    /// - What: трекпадные события приходят с `event.window == nil` —
    ///   тогда берётся текущая позиция мыши в окне ленты.
    /// - Dependencies: `scrollView`.
    package func isEventOverChat(_ event: NSEvent) -> Bool {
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
    package func observeFollowSignals(of scrollView: NSScrollView) {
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
        if name == NSScrollView.willStartLiveScrollNotification {
            isLiveScrolling = true
            noteUserScrollIntent()
        } else if name == NSScrollView.didEndLiveScrollNotification {
            isLiveScrolling = false
            lastUserScrollAt = Date()
        } else {
            if let origin = userScrollOrigin, let scrollView {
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
        guard let scrollView, let mapping = ChatScrollPrependMapping(scrollView: scrollView) else { return }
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
