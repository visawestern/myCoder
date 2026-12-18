import AppKit
import Foundation
import SwiftUI

import MyCoderCore
import MyCoderStorage


package enum ChatScrollMath {
    /// Target offset for a relative scroll, clamped to the real content range.
    /// A negative result would bounce past the top; anything past `maxOffset`
    /// would be clamped by NSScrollView anyway, but doing it here lets the API
    /// report the applied delta honestly instead of echoing the requested one.
    /// - Input: текущий offset, дельта прокрутки, реальный максимум.
    /// - Output: offset в диапазоне 0…maxOffset.
    /// - What: чистое клампирование относительной прокрутки.
    /// - Dependencies: нет.
    package static func targetOffset(current: CGFloat, delta: CGFloat, maxOffset: CGFloat) -> CGFloat {
        let maxY = max(0, maxOffset)
        return min(max(0, current + delta), maxY)
    }

    /// - Input: высота документа и высота вьюпорта.
    /// - Output: максимальный offset прокрутки (не меньше нуля).
    /// - What: чистая арифметика реального низа документа.
    /// - Dependencies: нет.
    package static func maxOffset(contentHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        max(0, contentHeight - viewportHeight)
    }

    /// - Input: смещение, максимум, допуск.
    /// - Output: true, если мы у нижней границы.
    /// - What: offset >= max(0,maxOffset)-slack.
    /// - Dependencies: нет.
    package static func isAtBottom(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 0) -> Bool {
        offset >= max(0, maxOffset) - slack
    }

    /// - Input: смещение и допуск.
    /// - Output: true, если у верхней границы.
    /// - What: offset <= slack.
    /// - Dependencies: нет.
    package static func isAtTop(offset: CGFloat, slack: CGFloat = 1) -> Bool {
        offset <= slack
    }

    /// Нужно ли прижать ленту к низу.
    ///
    /// Обычный случай — offset выше реального низа. Второй случай — перелёт
    /// ЗА низ: `scrollTo` по оценке `LazyVStack` уехал дальше, а документ
    /// затем сжался (стримящаяся строка оказалась короче оценки). Сырой
    /// `isAtBottom` считает такой offset «уже внизу», поэтому прижатие
    /// пропускалось, и вьюпорт оставался ниже контента — пустой белый экран
    /// (owner report 2026-12-13).
    /// - Input: текущий offset и реальный максимум.
    /// - Output: true, если offset вне диапазона низа (выше или ниже него).
    /// - What: детекция и недолёта, и перелёта за низ.
    /// - Dependencies: нет.
    package static func needsPin(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 2) -> Bool {
        let maxY = max(0, maxOffset)
        return offset < maxY - slack || offset > maxY + 0.5
    }

    /// Целевой offset прижатия к низу или nil, если прижимать нечего.
    /// Цель всегда клампится в реальный диапазон документа — перелёт за низ
    /// возвращается к `maxOffset`, а не остаётся за контентом.
    /// - Input: текущий offset и реальный максимум.
    /// - Output: maxOffset для прижатия или nil при no-op.
    /// - What: клампированная цель прижатия.
    /// - Dependencies: `needsPin`.
    package static func pinTarget(offset: CGFloat, maxOffset: CGFloat, slack: CGFloat = 2) -> CGFloat? {
        guard needsPin(offset: offset, maxOffset: maxOffset, slack: slack) else { return nil }
        return max(0, maxOffset)
    }

    /// Offset for following the latest answer. Input is the latest message's
    /// bottom in content coordinates, viewport size and the real scroll range;
    /// output keeps that bottom on the 80% reading line (20% of the viewport
    /// stays free below it), otherwise clamps to the document. Depends on no
    /// UI state.
    /// - Input: низ последнего сообщения, высота вьюпорта, максимум, доля линии чтения.
    /// - Output: offset для слежения за ответом.
    /// - What: ставит низ сообщения на линию 80% и зажимает в документ.
    /// - Dependencies: нет.
    package static func followedOffset(latestContentBottom: CGFloat,
                               viewportHeight: CGFloat,
                               maxOffset: CGFloat,
                               readingLineRatio: CGFloat = 0.8) -> CGFloat {
        let line = latestContentBottom - viewportHeight * readingLineRatio
        return min(max(0, line), max(0, maxOffset))
    }

    /// Followed offset derived from the LIVE document height instead of a
    /// remembered row frame.
    ///
    /// The row-frame variant goes stale the moment `LazyVStack` unmaterializes
    /// the last row (the reader scrolled away): the remembered bottom then
    /// points at an old message, and the chat treats the region around it as
    /// "pinned to the newest content" and yanks the reader back (owner report
    /// 2026-12-03: cannot scroll up past the second message at all). The
    /// document height is always fresh, and because the bottom padding is
    /// exactly the 20% reading cushion the line coincides with the real bottom
    /// offset.
    /// - Input: высота документа, вьюпорта, максимум, доля линии.
    /// - Output: offset слежения по живой геометрии.
    /// - What: не доверяет запомненному фрейму строки и делегирует перегрузке.
    /// - Dependencies: `followedOffset(latestContentBottom:…)`.
    package static func followedOffset(documentHeight: CGFloat,
                               viewportHeight: CGFloat,
                               maxOffset: CGFloat,
                               readingLineRatio: CGFloat = 0.8) -> CGFloat {
        guard documentHeight > 0, viewportHeight > 0 else { return max(0, maxOffset) }
        return followedOffset(
            latestContentBottom: documentHeight,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset,
            readingLineRatio: readingLineRatio
        )
    }

    /// Whether the viewport is pinned, decided on live geometry only.
    /// - Input: offset, высоты документа/вьюпорта, максимум, допуск.
    /// - Output: true, если вьюпорт приклеен к низу.
    /// - What: решает только по живой геометрии.
    /// - Dependencies: нет.
    package static func isFollowingDocumentBottom(offsetY: CGFloat,
                                          documentHeight: CGFloat,
                                          viewportHeight: CGFloat,
                                          maxOffset: CGFloat,
                                          slack: CGFloat = 1) -> Bool {
        guard documentHeight > 0, viewportHeight > 0 else { return false }
        let target = followedOffset(
            documentHeight: documentHeight,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset
        )
        return offsetY >= target - slack
    }

    /// Whether a changed document height needs a fresh follow offset. Input is
    /// the previous pin and old/new range; output is true for both growth and
    /// replacement/shrink, but never while the reader browses older content.
    /// - Input: был ли пин, старый и новый максимум.
    /// - Output: true, если нужен новый follow-offset.
    /// - What: реагирует на рост/замену, только пока читатель не ушёл вверх.
    /// - Dependencies: нет.
    package static func shouldReanchorFollowedContent(wasPinned: Bool,
                                               oldMaxOffset: CGFloat,
                                               newMaxOffset: CGFloat) -> Bool {
        wasPinned && abs(newMaxOffset - oldMaxOffset) > 1
    }

    /// Whether the viewport is pinned to the newest content.
    ///
    /// Raw `isAtBottom` is not enough: the chat keeps trailing views below the
    /// last message (the "Generating…" indicator, the bottom anchor, the scroll
    /// probe), so `maxOffset` sits below the followed offset while an answer
    /// streams. Checking against the reading line keeps the pin true through a
    /// whole stream, while any upward move past it clears the pin immediately.
    /// - Input: offset, низ последнего сообщения, высоты, максимум, допуск.
    /// - Output: true, если вьюпорт приклеен к свежему контенту.
    /// - What: сверяет с линией чтения, а не только с сырым низом.
    /// - Dependencies: нет.
    package static func isFollowingLatest(offsetY: CGFloat,
                                  latestContentBottom: CGFloat,
                                  viewportHeight: CGFloat,
                                  maxOffset: CGFloat,
                                  slack: CGFloat = 1) -> Bool {
        guard latestContentBottom > 0, viewportHeight > 0 else { return false }
        let target = followedOffset(
            latestContentBottom: latestContentBottom,
            viewportHeight: viewportHeight,
            maxOffset: maxOffset
        )
        return offsetY >= target - slack
    }
}

/// One observed scroll position (recorded on every clip-view bounds change).
package struct ChatScrollSample: Equatable {
    package let at: Date
    package let offsetY: CGFloat
    package let maxOffsetY: CGFloat

    package init(at: Date, offsetY: CGFloat, maxOffsetY: CGFloat) {
        self.at = at
        self.offsetY = offsetY
        self.maxOffsetY = maxOffsetY
    }
}
