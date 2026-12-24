import Foundation

import MyCoderCore
import MyCoderStorage
/// Всё, что строке фида нужно от общего списка сообщений, посчитанное
/// ОДИН раз на проход `body`: отображаемые сообщения, номера пар, id
/// последней строки и подписи пауз. Раньше эти значения были computed-
/// свойствами `ChatPanelView` и вызывались внутри `ForEach` — каждый
/// проход раскладки делал O(строк²) полных пересборок фида и замораживал
/// интерфейс на большом чате (живой фриз 2026-12-07).
package struct ChatFeedSnapshot {
    /// Сообщения после `MessageDisplayLogic.messagesForDisplay`.
    package let messages: [Message]
    /// Последовательные номера пар для явных диагностических запросов.
    /// Реальные строки фида используют стабильные pairKeys; не строим
    /// ещё один словарь и не хэшируем каждый id при каждом проходе body.
    package var pairIndices: [String: Int] {
        ChatPairIndexLogic.pairIndices(for: messages)
    }
    /// Стабильный ключ пары строки (`ChatPairIndexLogic.pairKeys`): не
    /// меняется при подгрузке страниц сверху и срезе головы окна.
    package let pairKeys: [String: Int]
    /// id последней строки — для `isLatest` в отчёте кадров.
    package let lastMessageID: String?
    /// Подпись паузы перед строкой; `nil`, если пауза меньше порога.
    package let separators: [String?]

    package var count: Int { messages.count }
    package var indexedMessages: ChatFeedIndexedMessages { ChatFeedIndexedMessages(messages) }
}

/// Indexed view of the existing array; avoids copying every message into an
/// enumerated tuple array each time SwiftUI rebuilds the feed.
package struct ChatFeedIndexedMessages: RandomAccessCollection {
    package typealias Index = Int
    package typealias Element = (offset: Int, element: Message)

    private let messages: [Message]

    /// - Input: already displayed messages, in feed order.
    /// - Output: a random-access view with the same offsets and message IDs.
    /// - What: retains the array's existing storage without enumerating it.
    /// - Dependencies: Array.
    init(_ messages: [Message]) {
        self.messages = messages
    }

    package var startIndex: Int { messages.startIndex }
    package var endIndex: Int { messages.endIndex }

    /// - Input: a valid feed index.
    /// - Output: the immediately following index.
    /// - What: forwards without enumerating the array.
    /// - Dependencies: Array.index(after:).
    package func index(after i: Int) -> Int { messages.index(after: i) }
    /// - Input: a valid feed index.
    /// - Output: the immediately preceding index.
    /// - What: forwards without enumerating the array.
    /// - Dependencies: Array.index(before:).
    package func index(before i: Int) -> Int { messages.index(before: i) }

    /// - Input: an index and a valid signed distance.
    /// - Output: the index at the given distance.
    /// - What: retains constant-time indexed access.
    /// - Dependencies: Array.index(_:offsetBy:).
    package func index(_ i: Int, offsetBy distance: Int) -> Int {
        messages.index(i, offsetBy: distance)
    }

    /// - Input: two valid feed indices.
    /// - Output: signed distance between those indices.
    /// - What: retains constant-time distance calculation.
    /// - Dependencies: Array.distance(from:to:).
    package func distance(from start: Int, to end: Int) -> Int {
        messages.distance(from: start, to: end)
    }

    package subscript(position: Int) -> Element { (position, messages[position]) }
}

package enum ChatFeedRenderLogic {
    /// Порог паузы между сообщениями, после которого показывается
    /// «Worked for …» (совпадает с прежним поведением `workedSeparator`).
    package static let separatorMinimumGap: TimeInterval = 5

    /// Собрать снимок фида за один проход.
    ///
    /// - Input: `messages` — сообщения стора в порядке отображения;
    ///   `minimumGap` — порог паузы.
    /// - Output: `ChatFeedSnapshot` с сообщениями, стабильными ключами пар,
    ///   последним id и подписями пауз (индекс `separators` совпадает с индексом строки).
    /// - What: один проход вместо пересборки фида на каждой строке `ForEach`.
    /// - Dependencies: `MessageDisplayLogic`, `ChatPairIndexLogic`,
    ///   `SessionSendLogic`.
    package static func snapshot(
        from messages: [Message],
        minimumGap: TimeInterval = separatorMinimumGap
    ) -> ChatFeedSnapshot {
        let displayed = MessageDisplayLogic.messagesForDisplay(messages)

        var separators: [String?] = []
        separators.reserveCapacity(displayed.count)
        for (index, current) in displayed.enumerated() {
            guard index > 0 else {
                separators.append(nil)
                continue
            }
            let previous = displayed[index - 1]
            let gap = current.timestamp.timeIntervalSince(previous.timestamp)
            if gap >= minimumGap {
                separators.append(SessionSendLogic.workedDurationLabel(
                    since: previous.timestamp,
                    until: current.timestamp
                ))
            } else {
                separators.append(nil)
            }
        }

        return ChatFeedSnapshot(
            messages: displayed,
            pairKeys: ChatPairIndexLogic.pairKeys(for: displayed),
            lastMessageID: displayed.last?.id,
            separators: separators
        )
    }
}
