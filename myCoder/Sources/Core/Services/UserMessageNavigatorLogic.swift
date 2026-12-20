import Foundation
import Foundation

/// Pure helpers for the floating chat navigator that jumps between the
/// user's own messages. Kept out of the view so the filtering, whitespace
/// normalization and 100-character hover preview are covered by tests.
package enum UserMessageNavigatorLogic {
    package static let previewCharacterLimit = 100

    /// User messages the navigator can jump to: the user's own messages that
    /// carry something to show.
    /// - Input: `messages` — [Message]
    /// - Output: [Message]
    /// - What: User messages the navigator can jump to: the user's own messages that carry something to show.
    /// - Dependencies: `Message`
    package static func userMessages(_ messages: [Message]) -> [Message] {
        messages.filter { message in
            message.role == .user && !preview(for: message).isEmpty
        }
    }

    /// - Input: `messages`.
    /// - Output: число пользовательских сообщений.
    /// - What: считает `userMessages`.
    /// - Dependencies: `userMessages`.
    package static func userMessageCount(_ messages: [Message]) -> Int {
        userMessages(messages).count
    }

    /// - Input: сообщение, лимит символов.
    /// - Output: короткий превью-текст.
    /// - What: берёт content, при пустом — имена файлов; режет по лимиту.
    /// - Dependencies: `normalizedPrefix`, `Message`.
    package static func preview(for message: Message,
                        limit: Int = previewCharacterLimit) -> String {
        var scan = normalizedPrefix(message.content, limit: limit)
        if scan.text.isEmpty, let files = message.files {
            scan = normalizedPrefix(files.map(\.name).joined(separator: ", "), limit: limit)
        }
        let text = scan.text.trimmingCharacters(in: .whitespaces)
        guard limit > 0, scan.hasMore else { return text }
        return text + "…"
    }

    /// The first `limit` characters of the whitespace-normalized text, and
    /// whether more normalized text follows.
    ///
    /// The scan STOPS as soon as the prefix is complete. Normalizing the
    /// whole message on every render froze the app on a megabyte-long paste
    /// (the navigator is re-evaluated on every layout pass), so only the
    /// beginning of the text is ever read.
    /// - Input: нет
    /// - Output: нет
    /// - What: The first `limit` characters of the whitespace-normalized text, and whether more normalized text follows.
    /// - Dependencies: `Characters`, `Element`
    package static func normalizedPrefix<Characters: Sequence>(
        _ characters: Characters,
        limit: Int
    ) -> (text: String, hasMore: Bool) where Characters.Element == Character {
        guard limit > 0 else { return ("", false) }
        var result = ""
        result.reserveCapacity(limit)
        var count = 0
        var pendingSpace = false
        var hasMore = false

        for character in characters {
            if character.isWhitespace {
                if count > 0 { pendingSpace = true }
                continue
            }
            if pendingSpace {
                pendingSpace = false
                if count >= limit {
                    hasMore = true
                    break
                }
                result.append(" ")
                count += 1
            }
            if count >= limit {
                hasMore = true
                break
            }
            result.append(character)
            count += 1
        }
        return (result, hasMore)
    }

    /// - Input: индекс и смещение.
    /// - Output: номер для кнопки навигации (1-based).
    /// - What: складывает индекс и смещение.
    /// - Dependencies: нет.
    package static func buttonTitle(index: Int, offset: Int = 0) -> String {
        "\(index + offset + 1)"
    }

    // MARK: - Центрирование текущего сообщения (U7)

    /// Пустое место сверху и снизу списка навигатора, чтобы первая и
    /// последняя запись могли встать в центр вьюпорта (280pt), а не
    /// прижимались к краю. Половина вьюпорта минус половина кнопки.
    package static let centeringPadding: CGFloat = 120

    /// С какого количества записей список перерастает вьюпорт навигатора.
    /// До этого отступ не нужен — он только добавил бы пустоты.
    package static let centeringPaddingThreshold = 12

    /// Вертикальный отступ списка навигатора.
    ///
    /// Вход: `itemCount` — число user-сообщений.
    /// Выход: `centeringPadding` для длинного списка (≥12), иначе 0.
    /// Зависимости: нет (чистая функция).
    /// - Input: `itemCount` — Int
    /// - Output: CGFloat
    /// - What: Вертикальный отступ списка навигатора.
    /// - Dependencies: нет
    package static func verticalPadding(itemCount: Int) -> CGFloat {
        itemCount >= centeringPaddingThreshold ? centeringPadding : 0
    }

    // MARK: - U8: оконный список навигатора

    /// Высота одной записи списка (кнопка 18pt + spacing 5pt).
    package static let navItemHeight: CGFloat = 23

    /// Радиус окна вокруг активного индекса: сколько записей рендерится
    /// по обе стороны. Окно ограничено (типично 2×30+1), поэтому активная
    /// запись СУЩЕСТВУЕТ в дереве всегда — и `ScrollViewReader.scrollTo`
    /// гарантированно срабатывает. LazyVStack же не материализует далёкие
    /// id, и центрирование молча не работало.
    package static let windowRadius = 30

    /// Диапазон видимых записей вокруг активного индекса.
    ///
    /// Вход: `currentIndex` — активный индекс (может выходить за границы);
    /// `total` — число записей; `radius` — половина окна.
    /// Выход: диапазон индексов `start..<end`, сжатый к краям списка.
    /// Зависимости: нет (чистая функция).
    /// - Input: `currentIndex` — Int, `total` — Int, `radius` — Int
    /// - Output: Range<Int>
    /// - What: Диапазон видимых записей вокруг активного индекса.
    /// - Dependencies: нет
    package static func windowRange(currentIndex: Int, total: Int, radius: Int = windowRadius) -> Range<Int> {
        guard total > 0 else { return 0..<0 }
        let clamped = min(max(0, currentIndex), total - 1)
        let start = max(0, clamped - radius)
        let end = min(total, clamped + radius + 1)
        return start..<end
    }

    /// Высота прозрачной вставки над окном: пропущенные записи сверху.
    ///
    /// Вход: `windowStart` — первый видимый индекс; `itemHeight` — высота записи.
    /// Выход: высота вставки в точках.
    /// Зависимости: нет (чистая функция).
    /// - Input: `windowStart` — Int, `itemHeight` — CGFloat
    /// - Output: CGFloat
    /// - What: Высота прозрачной вставки над окном: пропущенные записи сверху.
    /// - Dependencies: нет
    package static func topInsetHeight(windowStart: Int, itemHeight: CGFloat = navItemHeight) -> CGFloat {
        CGFloat(windowStart) * itemHeight
    }

    /// Высота прозрачной вставки под окном: пропущенные записи снизу.
    ///
    /// Вход: `windowEnd` — индекс за последним видимым; `total` — общее число;
    /// `itemHeight` — высота записи.
    /// Выход: высота вставки в точках.
    /// Зависимости: нет (чистая функция).
    /// - Input: `windowEnd` — Int, `total` — Int, `itemHeight` — CGFloat
    /// - Output: CGFloat
    /// - What: Высота прозрачной вставки под окном: пропущенные записи снизу.
    /// - Dependencies: нет
    package static func bottomInsetHeight(windowEnd: Int, total: Int, itemHeight: CGFloat = navItemHeight) -> CGFloat {
        CGFloat(max(0, total - windowEnd)) * itemHeight
    }
}

extension UserMessageNavigatorLogic {
    /// Sweep direction along the user-message list.
    package enum NavigatorDirection {
        case up
        case down
    }

    /// Index to jump to when stepping from `currentIndex`. Returns nil at the
    /// edges so callers can disable the corresponding button.
    /// - Input: `currentIndex` — Int, `direction` — NavigatorDirection, `messageCount` — Int
    /// - Output: Int?
    /// - What: Index to jump to when stepping from `currentIndex`. Returns nil at the edges so callers can disable the corresponding button.
    /// - Dependencies: `NavigatorDirection`
    package static func steppedIndex(from currentIndex: Int,
                             direction: NavigatorDirection,
                             messageCount: Int) -> Int? {
        guard messageCount > 0 else { return nil }
        let next = currentIndex + (direction == .up ? -1 : 1)
        return (0..<messageCount).contains(next) ? next : nil
    }

    /// The user message the reader is currently looking at: the one whose
    /// band contains the viewport's middle line, or the last message whose
    /// bottom edge sits above it.
    /// - Input: `visibleRect` — CGRect?, `frames` — [String: CGRect], `messages` — [Message]
    /// - Output: String?
    /// - What: The user message the reader is currently looking at: the one whose band contains the viewport's middle line, or the last message whose bottom edge sits above it.
    /// - Dependencies: `CGRect`, `Message`
    package static func currentUserMessageID(visibleRect: CGRect?,
                                     frames: [String: CGRect],
                                     messages: [Message]) -> String? {
        guard let visible = visibleRect, visible.height > 0, !frames.isEmpty else { return nil }
        let probe = visible.midY
        let bands: [(String, CGRect)] = messages.compactMap { message in
            guard let frame = frames[message.id], frame.height > 0 else { return nil }
            return (message.id, frame)
        }
        for (id, band) in bands where band.minY <= probe && band.maxY > probe {
            return id
        }
        let above = bands.filter { $0.1.maxY <= probe }
        if let last = above.last { return last.0 }
        return bands.first?.0
    }
}

/// Names the coordinate space in which chat rows report their frames so the
/// navigator can resolve the currently visible user message.
package enum ChatScrollSpace {
    package static let name = "chat-scroll-space"
    /// Content-relative space for row frames: they change only when content
    /// is added/removed, NOT on every scroll tick. Visibility is derived from
    /// the NSScrollView offset instead of per-frame preferences.
    package static let content = "chat-content-space"
}