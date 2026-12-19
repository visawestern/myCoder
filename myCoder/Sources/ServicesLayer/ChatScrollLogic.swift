import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage
package struct ChatScrollRevision: Equatable {
    package let messageCount: Int
    package let lastMessageID: String?
    package let content: String
    package let reasoning: String
    package let partCount: Int
    package let isStreaming: Bool

    package init(messageCount: Int, lastMessageID: String? = nil, content: String, reasoning: String, partCount: Int, isStreaming: Bool) {
        self.messageCount = messageCount
        self.lastMessageID = lastMessageID
        self.content = content
        self.reasoning = reasoning
        self.partCount = partCount
        self.isStreaming = isStreaming
    }
}

package enum ChatScrollLogic {
    package static let bottomAnchorID = "chat-bottom-anchor"

    /// Потолок общего числа сообщений сессии для eager-стека ленты (S1b,
    /// owner 2026-12-13): прыжок вниз попадал в оценённую пустоту
    /// `LazyVStack`, потому что последние строки не были материализованы.
    /// Вложенный «ленивый префикс + eager-хвост» на живой проверке
    /// раздувал высоту документа (оценки вложенного стека росли каждый
    /// проход), поэтому стек выбирается целиком по сессии: короткая сессия
    /// строится обычным `VStack` с настоящими высотами, длинная — ленивым,
    /// как раньше. Решение стабильно внутри сессии: общее число не меняется
    /// от подгрузки страниц.
    ///
    /// S1f (ускорение открытия) даёт параллельный преварм строк рендера
    /// в фоне (MessageStore), а не смену стека: порог остаётся 250, иначе
    /// длинные чаты рискуют белым экраном на ленивом старте (план п.2).
    package static let eagerFeedLimit = 250

    /// - Input: общее число сообщений сессии.
    /// - Output: true — ленту можно строить eager-`VStack`-ом.
    /// - What: короткий чат целиком размечен; длинный остаётся ленивым.
    /// - Dependencies: `eagerFeedLimit`.
    package static func usesEagerFeedStack(totalMessageCount: Int) -> Bool {
        totalMessageCount <= eagerFeedLimit
    }

    /// - Input: фаза прокрутки SwiftUI (`onScrollPhaseChange`, macOS 15+).
    /// - Output: true, если ленту двигает сам пользователь.
    /// - What: касание, перетаскивание и инерция после жеста — жест;
    ///   `.animating` (программная прокрутка) и `.idle` — нет.
    /// - Dependencies: `ScrollPhase`.
    package static func isUserDrivenPhase(_ phase: ScrollPhase) -> Bool {
        phase == .tracking || phase == .interacting || phase == .decelerating
    }

    /// Minimum breathing room between the newest message and the composer.
    /// The 20% reading cushion is normally larger; this floor only keeps tiny
    /// or not-yet-measured viewports from collapsing the gap to zero.
    package static let bottomContentInset: CGFloat = 20

    /// The newest line sits on the 80% reading line: the bottom 20% of the
    /// viewport stays free below it, so the composer never covers the answer
    /// and the eye does not have to chase the very bottom edge. A constant
    /// cushion (not a streaming-only one) keeps the scroll position stable
    /// when generation ends — removing half a viewport at completion made the
    /// chat jump (owner report 2026-12-03).
    package static let readingLineRatio: CGFloat = 0.8

    /// Trailing space that lets the newest content rest on the reading line.
    /// Input is the viewport height; output is 20% of it (0 for unknown).
    /// - Input: `viewportHeight` — CGFloat
    /// - Output: CGFloat
    /// - What: Trailing space that lets the newest content rest on the reading line.
    /// - Dependencies: нет
    package static func bottomReadingCushion(viewportHeight: CGFloat) -> CGFloat {
        guard viewportHeight > 0 else { return 0 }
        return viewportHeight * (1 - readingLineRatio)
    }

    /// Total bottom space inside the chat scroll view: exactly the 20% reading
    /// cushion, with `bottomContentInset` as the floor for tiny or not-yet
    /// measured viewports.
    ///
    /// The padding is NOT additive with the cushion. If it were, the document
    /// would end below the reading line, the followed offset would differ from
    /// `maxOffset`, and the raw `isAtBottom` check would report "not pinned"
    /// while the chat is actually following — auto-scroll would stop after the
    /// first chunk. Keeping the two equal makes the reading-line offset the
    /// real bottom offset (owner report 2026-12-03: 36 pt reserve instead of
    /// the required 20%).
    /// - Input: `viewportHeight` — CGFloat
    /// - Output: CGFloat
    /// - What: Total bottom space inside the chat scroll view: exactly the 20% reading cushion, with `bottomContentInset` as the floor for tiny or not-yet measured viewports.
    /// - Dependencies: нет
    package static func bottomContentPadding(viewportHeight: CGFloat) -> CGFloat {
        max(bottomReadingCushion(viewportHeight: viewportHeight), bottomContentInset)
    }

    /// The bottom sentinel counts as visible when it reaches the viewport's
    /// bottom edge (inside it, intersecting it, or within `tolerance` just
    /// below it). Unknown frames report `nil` so callers keep their previous
    /// state instead of jumping.
    /// - Input: `bottomFrame` — CGRect, `viewport` — CGRect, `tolerance` — CGFloat
    /// - Output: Bool?
    /// - What: The bottom sentinel counts as visible when it reaches the viewport's bottom edge (inside it, intersecting it, or within `tolerance` just below it). Unknown frames report `nil` so callers keep their previous state instead of jumping.
    /// - Dependencies: `CGRect`
    package static func bottomVisibility(
        bottomFrame: CGRect,
        viewport: CGRect,
        tolerance: CGFloat = 1
    ) -> Bool? {
        guard !viewport.isEmpty, bottomFrame.height > 0 else { return nil }
        if viewport.intersects(bottomFrame) { return true }
        let nearBottom = bottomFrame.maxY >= viewport.maxY - tolerance
            && bottomFrame.minY <= viewport.maxY + tolerance
        return nearBottom
    }

    /// Auto-scroll is suppressed for this long after the user's last wheel
    /// scroll, so reading older messages is never yanked back to the bottom
    /// while the pin state (measured from layout preferences) is still
    /// catching up.

    /// Direction of the user's last wheel gesture.
    package enum WheelDirection: String, Equatable {
        case up
        case down
    }

    /// Direction of a wheel gesture from AppKit's `scrollingDeltaY`.
    ///
    /// `NSScrollView` decreases its offset when the user scrolls up, and
    /// `NSEvent.scrollingDeltaY` is negative for that movement. The old inline
    /// ternary treated a positive delta as "up", so the upward-reading
    /// protection never engaged and streaming yanked the reader back down
    /// (owner report 2026-12-03).
    /// - Input: `scrollingDeltaY` — CGFloat
    /// - Output: WheelDirection?
    /// - What: Direction of a wheel gesture from AppKit's `scrollingDeltaY`.
    /// - Dependencies: `WheelDirection`
    package static func wheelDirection(scrollingDeltaY: CGFloat) -> WheelDirection? {
        guard abs(scrollingDeltaY) > 0.001 else { return nil }
        return scrollingDeltaY < 0 ? .up : .down
    }

    /// Signed `CGEvent` wheel value for a requested content direction.
    ///
    /// Positive `wheel1` scrolls the content down (offset grows); scrolling up
    /// needs a negative value. The diagnostics API used the opposite sign, so
    /// `direction: "up"` actually scrolled down.
    /// - Input: `direction` — WheelDirection, `pixels` — Int32
    /// - Output: Int32
    /// - What: Signed `CGEvent` wheel value for a requested content direction.
    /// - Dependencies: `WheelDirection`, `Int32`
    package static func wheelEventDelta(direction: WheelDirection, pixels: Int32) -> Int32 {
        direction == .up ? -abs(pixels) : abs(pixels)
    }





    /// The bottom anchor is considered "glued" to the viewport when its bottom
    /// edge sits within `slack` points of the viewport's bottom edge. When
    /// glued, no scroll is needed — scrolling anyway fights the user and
    /// causes micro-jitter.
    package static let glueSlack: CGFloat = 6

    /// - Input: нижний фрейм, вьюпорт, допуск.
    /// - Output: true, если низ контента приклеен к вьюпорту.
    /// - What: проверяет близость нижней границы и непустые размеры.
    /// - Dependencies: `glueSlack`.
    package static func anchorIsGlued(
        bottomFrame: CGRect,
        viewport: CGRect,
        slack: CGFloat = glueSlack
    ) -> Bool {
        guard !viewport.isEmpty, bottomFrame.height > 0 else { return false }
        return abs(bottomFrame.maxY - viewport.maxY) <= slack
    }

    /// - Input: `messages`.
    /// - Output: снимок ревизии: число, id, контент последнего.
    /// - What: строит ключ для решения о перерисовке.
    /// - Dependencies: `ChatScrollRevision`, `Message`.
    package static func revision(messages: [Message]) -> ChatScrollRevision {
        let last = messages.last
        return ChatScrollRevision(
            messageCount: messages.count,
            lastMessageID: last?.id,
            content: last?.content ?? "",
            reasoning: last?.reasoning ?? "",
            partCount: last?.parts.count ?? 0,
            isStreaming: last?.isStreaming ?? false
        )
    }


    /// A freshly appended message is a hard reason to follow: the user asked
    /// for the latest state (used to open a chat / switch to it).
    /// - Input: `oldCount` — Int, `newCount` — Int, `oldLastMessageID` — String?, `newLastMessageID` — String?
    /// - Output: Bool
    /// - What: A freshly appended message is a hard reason to follow: the user asked for the latest state (used to open a chat / switch to it).
    /// - Dependencies: нет
    package static func shouldScrollAfterNewMessage(
        oldCount: Int,
        newCount: Int,
        oldLastMessageID: String?,
        newLastMessageID: String?
    ) -> Bool {
        guard newCount > oldCount else { return false }
        return newLastMessageID != oldLastMessageID
    }


    /// - Input: старый и новый id.
    /// - Output: true, если новый id непустой и отличается.
    /// - What: не скроллит при повторном выборе.
    /// - Dependencies: нет.
    package static func shouldScrollOnSessionChange(oldSessionID: String?, newSessionID: String?) -> Bool {
        guard let newSessionID, !newSessionID.isEmpty else { return false }
        return newSessionID != oldSessionID
    }

    /// - Input: виден ли низ и число сообщений.
    /// - Output: true, если кнопка «вниз» нужна.
    /// - What: не на дне и есть сообщения.
    /// - Dependencies: нет.
    package static func showsScrollToBottomButton(isBottomVisible: Bool, messageCount: Int) -> Bool {
        !isBottomVisible && messageCount > 0
    }

    /// - Input: offset, максимальный offset, масштаб backing окна.
    /// - Output: true, когда начало клипа совпадает с нижней границей в пределах
    ///   ошибки меньше одного физического пикселя.
    /// - What: ровно один физический пиксель вне низа уже считается уходом.
    /// - Dependencies: backingPixel.
    package static func isAtPhysicalBottom(offsetY: CGFloat, maxOffsetY: CGFloat, backingScale: CGFloat) -> Bool {
        abs(offsetY - maxOffsetY) < backingPixel(backingScale)
    }

    /// - Input: масштаб окна (физические пиксели на одну точку AppKit).
    /// - Output: размер одного физического пикселя в точках.
    /// - What: безопасный масштаб 1 при отсутствующем замере.
    /// - Dependencies: CGFloat.
    private static func backingPixel(_ scale: CGFloat) -> CGFloat {
        scale.isFinite && scale > 0 ? 1 / scale : 1
    }

    /// Автопрокрутка по правилу владельца: включена, пока не видна кнопка
    /// «вниз»; выключается от любого сдвига вверх (колесо или ползунок,
    /// хоть на миллиметр), включается обратно при возврате в самый низ.
    /// Рост контента сам по себе follow не выключает — иначе кнопка
    /// мигала бы посреди стрима.
    ///
    /// - Input: предыдущий/текущий offsetY, факт достижения реального низа, прошлый follow,
    ///   якорь у низа (кумулятивный уход вверх мелкими шагами).
    /// - Output: новый follow.
    /// - What: следование отключает реальный уход вверх; у низа сохраняется
    ///   включённое следование. Выключенное возвращает только жест в сторону
    ///   низа: кламп раскладки не считается новым намерением читателя.
    /// - Dependencies: none.
    ///
    /// `isUserScrolling` (C1, 2026-12-12): сдвиг вверх выключает follow,
    /// только если его сделал пользователь (колесо, трекпад, ползунок,
    /// API). Уточнение высот LazyVStack, кламп offset при сжатии документа
    /// и анимация scrollTo тоже уменьшают offset — раньше это гасило latch:
    /// кнопка «вниз» мигала, стрим переставал следовать, а переход вниз
    /// бросал повторные прижатия на полпути.
    ///
    /// S11 (owner 2026-12-12): сдвиг вверх при НЕ сжавшемся документе —
    /// всегда уход от низа, даже если жест не распознан (ползунок, клавиши,
    /// scrollTo навигатора, трекпад без live-scroll). Кламп и уточнение
    /// высот LazyVStack уменьшают offset только вместе с высотой документа,
    /// поэтому их это правило не задевает. Без замеров высоты
    /// (`previousMaxOffsetY == nil`) действует прежнее правило C1.
    package static func followingTail(previousOffsetY: CGFloat,
                              currentOffsetY: CGFloat,
                              isAtBottom: Bool,
                              wasFollowing: Bool,
                              isUserScrolling: Bool = true,
                              previousMaxOffsetY: CGFloat? = nil,
                              currentMaxOffsetY: CGFloat? = nil,
                              anchorOffsetY: CGFloat? = nil,
                              backingScale: CGFloat = 1) -> Bool {
        let pixel = backingPixel(backingScale)
        if isAtBottom {
            if wasFollowing { return true }
            guard isUserScrolling, currentOffsetY > previousOffsetY else { return false }
            if let previousMaxOffsetY, let currentMaxOffsetY {
                return abs(currentMaxOffsetY - previousMaxOffsetY) < pixel
            }
            return true
        }
        // Сумма мелких дельт трекпада тоже считается от последнего настоящего
        // низа. Один физический пиксель включительно, а не допуск в пунктах.
        let stepUp = previousOffsetY - currentOffsetY >= pixel
        let cumulativeUp = anchorOffsetY.map { $0 - currentOffsetY >= pixel } ?? false
        let movedUp = stepUp || cumulativeUp
        if isUserScrolling, movedUp { return false }
        if movedUp, let previousMaxOffsetY, let currentMaxOffsetY,
           previousMaxOffsetY - currentMaxOffsetY < pixel {
            return false
        }
        return wasFollowing
    }

    /// Нужно ли вернуть ленту к низу после сдвига раскладки (C2).
    ///
    /// - Input: latch следования, жест пользователя, признак «у низа»,
    ///   предыдущий и текущий максимумы документа.
    /// - Output: true — следование включено, низ уехал не от руки
    ///   пользователя и документ НЕ вырос.
    /// - What: рост документа — раскрытие спойлера/новые строки поверх:
    ///   прижатие туда дёргало чтение вниз (owner 14.12); стрим при этом
    ///   ведёт `shouldPinToBottom` по чанкам, а не этот репин. Репин
    ///   нужен лишь когда документ не вырос (композер, кламп, домеривание).
    /// - Dependencies: нет.
    package static func shouldRepinAfterLayoutDrift(isFollowing: Bool,
                                            isUserScrolling: Bool,
                                            isAtBottom: Bool,
                                            previousMaxOffsetY: CGFloat? = nil,
                                            currentMaxOffsetY: CGFloat? = nil) -> Bool {
        guard isFollowing, !isUserScrolling, !isAtBottom else { return false }
        if let previousMaxOffsetY, let currentMaxOffsetY {
            return currentMaxOffsetY <= previousMaxOffsetY + 0.5
        }
        return true
    }

    /// Тянет ли ленту к низу при росте контента: только пока включён latch
    /// следования (кнопки «вниз» нет) и вьюпорт ещё не у самого низа.
    ///
    /// - Input: latch следования, текущий offsetY и максимальный offsetY.
    /// - Output: true — нужно прижать к низу; false — скролл не трогать
    ///   (читатель наверху истории или уже у низа).
    /// - What: автопрокрутка стрима работает ровно пока нет кнопки «вниз»;
    ///   как только пользователь ушёл вверх (latch выключен), лента не тянется.
    /// - Dependencies: `isAtPhysicalBottom`.
    package static func shouldPinToBottom(isFollowing: Bool, offsetY: CGFloat, maxOffsetY: CGFloat,
                                         backingScale: CGFloat = 1) -> Bool {
        isFollowing && !isAtPhysicalBottom(offsetY: offsetY, maxOffsetY: maxOffsetY, backingScale: backingScale)
    }
}

/// Изменяемое состояние скролла, которое НЕ должно перерисовывать панель
/// чата (C4, 2026-12-12). Раньше `lastScrollOffsetY` был `@State` и
/// писался на каждом тике скролла. Класс в `@State` создаётся один раз на
/// панель, а запись его полей SwiftUI не отслеживает.
package final class ChatScrollTracking {

    package init() {}
    /// Offset прошлого снапшота: по направлению сдвига считается latch.
    package var lastOffsetY: CGFloat = 0
    /// Якорь у низа: offset в последний момент, когда лента была у самого
    /// низа. Кумулятивный уход вверх от якоря (>0.5pt) гасит follow даже
    /// если каждый шаг трекпада/колеса мельче порога шага (owner 15.12).
    /// При сжатии документа якорь клампится к новому низу во вью.
    package var followAnchorOffsetY: CGFloat = 0
    /// До этого момента активное сообщение навигатора не пересчитывается:
    /// идёт программный переход, промежуточные строки не должны мигать.
    package var currentMessageFrozenUntil: Date?
    /// Максимальный offset прошлого снапшота: сжатие документа отличает
    /// кламп раскладки от настоящего сдвига вверх (S11).
    package var lastMaxOffsetY: CGFloat = 0
    /// S11: после программного ухода от низа (навигатор, фокус, якорь) до
    /// этого момента latch не включается и лента не тянется вниз — даже
    /// если запоздавший снапшот ещё видит старый низ.
    package var followSuppressedUntil: Date?

    /// Явное открытие/клик «вниз» до последнего шага раскладки или отмены.
    package var pendingTailJump: UUID?
    /// Открытие ещё ждёт первую опубликованную историю именно этого чата.
    package var pendingOpeningTail: UUID?
    /// Живой клип уже ушёл от нижней точки, а SwiftUI ещё не принял уведомление.
    package var releasedByLiveOffset = false

    /// - Input: нет.
    /// - Output: метка текущего явного перехода.
    /// - What: новый переход отменяет отложенные шаги предыдущего.
    /// - Dependencies: `pendingTailJump`.
    package func beginTailJump() -> UUID {
        let ticket = UUID()
        pendingTailJump = ticket
        return ticket
    }

    /// - Input: момент проверки.
    /// - Output: true, пока идёт программный уход от низа.
    /// - What: сравнивает с `followSuppressedUntil`.
    /// - Dependencies: нет.
    package func isFollowSuppressed(now: Date = Date()) -> Bool {
        guard let until = followSuppressedUntil else { return false }
        return now < until
    }

    /// - Input: живой снимок, состояние следования, масштаб и действие прижатия.
    /// - Output: нет; безопасное действие выполняется не более одного раза.
    /// - What: все автоматические прижатия проверяются по позиции до роста.
    /// - Dependencies: `ChatScrollLogic`, `rememberLiveTail`.
    package func followLiveTailIfAllowed(
        _ snapshot: ChatScrollBridge.Snapshot, wasFollowing: Bool, backingScale: CGFloat,
        pin: () -> ChatScrollBridge.Snapshot
    ) {
        guard !releasedByLiveOffset, ChatScrollLogic.shouldPinToBottom(
            isFollowing: wasFollowing, offsetY: snapshot.offsetY,
            maxOffsetY: snapshot.maxOffsetY, backingScale: backingScale
        ) else { return }
        // Правило владельца: один физический пиксель вверх отключает
        // автопрокрутку во время стрима. Новый чанк тянет дальше только
        // клип, стоявший у реального низа ДО роста документа. Снимок
        // проверяется до отложенного уведомления AppKit, в масштабе окна
        // (включая Retina). Явное открытие/клик «вниз» обслуживаются отдельно.
        guard ChatScrollLogic.followingTail(
            previousOffsetY: lastOffsetY, currentOffsetY: snapshot.offsetY,
            isAtBottom: false, wasFollowing: wasFollowing, isUserScrolling: false,
            previousMaxOffsetY: lastMaxOffsetY, currentMaxOffsetY: snapshot.maxOffsetY,
            anchorOffsetY: followAnchorOffsetY, backingScale: backingScale
        ) else {
            releasedByLiveOffset = true
            return
        }
        rememberLiveTail(pin(), backingScale: backingScale)
    }

    /// - Input: живой снимок после прижатия и масштаб окна.
    /// - Output: нет; подтверждённый низ записан до следующего уведомления.
    /// - What: следующий чанк не сравнивает клип с низом позапрошлого чанка.
    /// - Dependencies: `ChatScrollLogic.isAtPhysicalBottom`.
    package func rememberLiveTail(_ landed: ChatScrollBridge.Snapshot, backingScale: CGFloat) {
        guard landed.viewportHeight > 0, ChatScrollLogic.isAtPhysicalBottom(
            offsetY: landed.offsetY, maxOffsetY: landed.maxOffsetY, backingScale: backingScale
        ) else { return }
        lastOffsetY = landed.offsetY
        lastMaxOffsetY = landed.maxOffsetY
        followAnchorOffsetY = landed.offsetY
    }

    /// - Input: метка выполненного перехода.
    /// - Output: нет.
    /// - What: завершает только свой переход, не отменяя более новый.
    /// - Dependencies: `pendingTailJump`.
    package func finishTailJump(_ ticket: UUID) {
        if pendingTailJump == ticket { pendingTailJump = nil }
    }

    /// - Input: момент проверки.
    /// - Output: true, пока идёт программный переход навигатора.
    /// - What: сравнивает с `currentMessageFrozenUntil`.
    /// - Dependencies: нет.
    package func isCurrentMessageFrozen(now: Date = Date()) -> Bool {
        guard let until = currentMessageFrozenUntil else { return false }
        return now < until
    }
}
