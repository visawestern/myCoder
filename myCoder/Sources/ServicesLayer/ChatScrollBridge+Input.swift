import AppKit
import Foundation

/// Existing gesture and physical-tail evidence, with exact local native-scene admission.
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
        guard passiveSceneID == nil || passiveBoundScrollView != nil else { return false }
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
        guard passiveSceneID == nil || passiveBoundScrollView != nil else { return }
        let now = Date()
        let recent = lastUserScrollAt.map { now.timeIntervalSince($0) < Self.userScrollWindow } ?? false
        if towardTail != nil || !recent {
            userScrollInputVersion &+= 1
            userScrollOrigin = passiveBoundScrollView.map { snapshot(for: $0) }
            userScrollTowardTail = towardTail
            userScrollGeometryChanged = false
            userScrollArrival = nil
            if towardTail == true, let origin = userScrollOrigin, isAtInputTail(origin) {
                let version = userScrollInputVersion
                let binding = bindingEpoch
                userScrollArrival = (version, origin.offsetY)
                Task { @MainActor [weak self] in
                    guard let self, self.bindingEpoch == binding, self.userScrollInputVersion == version,
                          self.userScrollArrival?.version == version, let view = self.passiveBoundScrollView else { return }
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
              userScrollTowardTail != false, let origin = userScrollOrigin, let scrollView = passiveBoundScrollView else { return }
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
        guard passiveBoundScrollView === view, userScrollInputVersion == version,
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
        guard passiveSceneID == nil || passiveBoundScrollView != nil else { return nil }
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
        // An ambiguous/foreign local event cannot affect another scene's input state.
        guard passiveSceneID == nil || isEventOverChat(event) else { return }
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
        guard let scrollView = passiveBoundScrollView, let window = scrollView.window,
              (passiveSceneID == nil && event.window == nil) || event.window === window,
              let responder = window.firstResponder as? NSView else { return false }
        return responder === scrollView || responder.isDescendant(of: scrollView)
    }

    /// - Input: событие мыши/колеса.
    /// - Output: true, если указатель внутри видимой области ленты.
    /// - What: трекпадные события приходят с `event.window == nil` —
    ///   тогда берётся текущая позиция мыши в окне ленты.
    /// - Dependencies: `scrollView`.
    package func isEventOverChat(_ event: NSEvent) -> Bool {
        guard let scrollView = passiveBoundScrollView, let window = scrollView.window else { return false }
        if passiveSceneID != nil && event.window !== window { return false }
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

}
