import Foundation

import MyCoderCore
import MyCoderStorage

/// Persisted chat and message IDs have byte identity. Swift's ordinary
/// String equality treats canonical Unicode spellings as equal, which is
/// correct for prose but not for the keys used to own reconstructible rows.
package struct RenderedCacheID: Hashable, Sendable, ExpressibleByStringLiteral {
    package let rawValue: String

    package init(_ value: String) {
        rawValue = value
    }

    package init(stringLiteral value: String) {
        self.init(value)
    }

    /// - Input: two stored identifier spellings.
    /// - Output: true only for identical UTF-8 units.
    /// - What: compares exact identity rather than visual Unicode equivalence.
    /// - Dependencies: String.UTF8View.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rawValue.utf8.elementsEqual(rhs.rawValue.utf8)
    }

    /// - Input: the dictionary's hasher.
    /// - Output: hash of the exact stored identifier.
    /// - What: hash bytes without copying the identifier into a second key.
    /// - Dependencies: Hasher, String.UTF8View.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(rawValue.utf8.count)
        for byte in rawValue.utf8 {
            hasher.combine(byte)
        }
    }
}

/// Ключ записи кэша отрендеренных сообщений: пара (чат, номер пары).
/// Номер пары — позиция пары «вопрос + ответ» в чате (0-based).
package struct RenderedMessageKey: Hashable, Sendable {
    package let sessionID: String
    package let pairIndex: Int

    package init(sessionID: String, pairIndex: Int) {
        self.sessionID = sessionID
        self.pairIndex = pairIndex
    }

    /// - Input: two pair keys.
    /// - Output: true only for the same exact chat and pair index.
    /// - What: keeps stored chat spellings distinct.
    /// - Dependencies: RenderedCacheID.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.pairIndex == rhs.pairIndex && RenderedCacheID(lhs.sessionID) == RenderedCacheID(rhs.sessionID)
    }

    /// - Input: the dictionary's hasher.
    /// - Output: hash of the exact chat identity and pair index.
    /// - What: matches the custom pair-key equality.
    /// - Dependencies: RenderedCacheID, Hasher.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(RenderedCacheID(sessionID))
        hasher.combine(pairIndex)
    }
}

/// Неизменяемое состояние кэша отрендеренных сообщений, над которым
/// работают чистые функции `RenderedMessageCacheLogic`. Хранит только
/// индексы и порядок доступа — без самих данных рендера.
package struct RenderedCacheState: Equatable, Sendable {
    /// Пары каждого чата в порядке появления (старая → новая).
    package var chatPairOrder: [RenderedCacheID: [Int]] = [:]
    /// Сессии от самой старой к самой новой по последнему доступу.
    package var globalAccessOrder: [RenderedCacheID] = []
    /// Общее число пар во всех чатах.
    package var totalPairs = 0
}

/// Чистая логика LRU-эвикции кэша отрендеренных сообщений.
/// Лимиты: 100 пар на чат, 500 пар суммарно по всем чатам.
/// Вытеснение: при переполнении чата — самые старые пары ЭТОГО чата;
/// при глобальном переполнении — пары самого старого чата (LRU).
package enum RenderedMessageCacheLogic {
    package static let perChatLimit = 100
    package static let globalLimit = 500

    /// Может ли строка сообщения попасть в кэш отрендеренных пар.
    ///
    /// Вход: `isStreaming` — идёт ли ответ прямо сейчас.
    /// Выход: false для стриминга (промежуточный текст не закрепляется),
    /// true, когда ответ завершён.
    /// Зависимости: нет (чистая функция).
    /// - Input: `isStreaming` — Bool
    /// - Output: Bool
    /// - What: Может ли строка сообщения попасть в кэш отрендеренных пар.
    /// - Dependencies: нет
    package static func shouldCache(isStreaming: Bool) -> Bool {
        !isStreaming
    }

    /// Отметить обращение к чату: он становится самым «свежим».
    ///
    /// Вход: `sessionID`; `state`.
    /// Выход: новое состояние с чатом в конце `globalAccessOrder`.
    /// Зависимости: нет (чистая функция).
    /// - Input: `sessionID` — String, `state` — RenderedCacheState
    /// - Output: RenderedCacheState
    /// - What: Отметить обращение к чату: он становится самым «свежим».
    /// - Dependencies: `RenderedCacheState`
    package static func recordAccess(sessionID: String, state: RenderedCacheState) -> RenderedCacheState {
        let owner = RenderedCacheID(sessionID)
        if state.globalAccessOrder.last == owner { return state }
        var next = state
        next.globalAccessOrder.removeAll { $0 == owner }
        next.globalAccessOrder.append(owner)
        return next
    }

    /// Следующий свободный номер пары для чата: максимальный + 1.
    ///
    /// Вход: `sessionID`; `state`.
    /// Выход: номер пары для следующей вставки.
    /// Зависимости: нет (чистая функция).
    /// - Input: `sessionID` — String, `state` — RenderedCacheState
    /// - Output: Int
    /// - What: Следующий свободный номер пары для чата: максимальный + 1.
    /// - Dependencies: `RenderedCacheState`
    package static func nextPairIndex(sessionID: String, state: RenderedCacheState) -> Int {
        (state.chatPairOrder[RenderedCacheID(sessionID)]?.max() ?? -1) + 1
    }

    /// Вставить пару и выполнить эвикцию по обоим лимитам.
    ///
    /// Вход: `sessionID`; `pairIndex`; `state`.
    /// Выход: новое состояние + список ключей, которые нужно выгрузить
    /// из памяти (старейшие пары чата при 100; пары самого старого чата
    /// при 500).
    /// Зависимости: нет (чистая функция).
    /// - Input: `sessionID` — String, `pairIndex` — Int, `state` — RenderedCacheState
    /// - Output: (state: RenderedCacheState, evicted: [RenderedMessageKey])
    /// - What: Вставить пару и выполнить эвикцию по обоим лимитам.
    /// - Dependencies: `RenderedCacheState`, `RenderedMessageKey`
    package static func insert(
        sessionID: String,
        pairIndex: Int,
        state: RenderedCacheState
    ) -> (state: RenderedCacheState, evicted: [RenderedMessageKey]) {
        var next = state
        var evicted: [RenderedMessageKey] = []

        let owner = RenderedCacheID(sessionID)
        var pairs = next.chatPairOrder[owner] ?? []
        if !pairs.contains(pairIndex) {
            pairs.append(pairIndex)
            next.totalPairs += 1
        }

        // Пер-чатный лимит: вытесняются самые старые пары ЭТОГО чата.
        while pairs.count > perChatLimit, let oldest = pairs.first {
            pairs.removeFirst()
            evicted.append(RenderedMessageKey(sessionID: sessionID, pairIndex: oldest))
            next.totalPairs -= 1
        }
        if pairs.isEmpty {
            next.chatPairOrder[owner] = nil
            next.globalAccessOrder.removeAll { $0 == owner }
        } else {
            next.chatPairOrder[owner] = pairs
            next = recordAccess(sessionID: sessionID, state: next)
        }

        // Глобальный лимит: выгружаются пары самого старого чата (LRU).
        while next.totalPairs > globalLimit,
              let oldestSession = next.globalAccessOrder.first,
              var oldestPairs = next.chatPairOrder[oldestSession] {
            guard let oldest = oldestPairs.first else { break }
            oldestPairs.removeFirst()
            next.totalPairs -= 1
            evicted.append(RenderedMessageKey(sessionID: oldestSession.rawValue, pairIndex: oldest))
            if oldestPairs.isEmpty {
                next.chatPairOrder[oldestSession] = nil
                next.globalAccessOrder.removeFirst()
            } else {
                next.chatPairOrder[oldestSession] = oldestPairs
            }
        }
        return (next, evicted)
    }

    /// - Input: one exact pair key and existing LRU state.
    /// - Output: updated state and whether that pair was actually removed.
    /// - What: retire an empty derived pair without recording an access or
    ///   removing its owner's remaining pairs.
    /// - Dependencies: RenderedCacheID, RenderedCacheState.
    package static func removePair(key: RenderedMessageKey, state: RenderedCacheState)
        -> (state: RenderedCacheState, removed: Bool) {
        let owner = RenderedCacheID(key.sessionID)
        guard var pairs = state.chatPairOrder[owner],
              let index = pairs.firstIndex(of: key.pairIndex),
              state.totalPairs > 0 else { return (state, false) }
        var next = state
        pairs.remove(at: index)
        next.totalPairs -= 1
        if pairs.isEmpty {
            next.chatPairOrder[owner] = nil
            next.globalAccessOrder.removeAll { $0 == owner }
        } else {
            next.chatPairOrder[owner] = pairs
        }
        return (next, true)
    }

    /// Удалить чат целиком: все его пары освобождаются.
    ///
    /// Вход: `sessionID`; `state`.
    /// Выход: новое состояние + список освобождённых ключей.
    /// Зависимости: нет (чистая функция).
    /// - Input: `sessionID` — String, `state` — RenderedCacheState
    /// - Output: (state: RenderedCacheState, removed: [RenderedMessageKey])
    /// - What: Удалить чат целиком: все его пары освобождаются.
    /// - Dependencies: `RenderedCacheState`, `RenderedMessageKey`
    package static func removeChat(
        sessionID: String,
        state: RenderedCacheState
    ) -> (state: RenderedCacheState, removed: [RenderedMessageKey]) {
        var next = state
        var removed: [RenderedMessageKey] = []
        let owner = RenderedCacheID(sessionID)
        if let pairs = next.chatPairOrder.removeValue(forKey: owner) {
            for pair in pairs {
                removed.append(RenderedMessageKey(sessionID: sessionID, pairIndex: pair))
            }
            next.totalPairs -= pairs.count
        }
        next.globalAccessOrder.removeAll { $0 == owner }
        return (next, removed)
    }
}
