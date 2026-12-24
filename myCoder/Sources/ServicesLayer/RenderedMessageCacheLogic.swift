import Foundation

import MyCoderCore
import MyCoderStorage
/// Ключ записи кэша отрендеренных сообщений: пара (чат, номер пары).
/// Номер пары — позиция пары «вопрос + ответ» в чате (0-based).
package struct RenderedMessageKey: Hashable, Sendable {
    package let sessionID: String
    package let pairIndex: Int

    package init(sessionID: String, pairIndex: Int) {
        self.sessionID = sessionID
        self.pairIndex = pairIndex
    }
}

/// Неизменяемое состояние кэша отрендеренных сообщений, над которым
/// работают чистые функции `RenderedMessageCacheLogic`. Хранит только
/// индексы и порядок доступа — без самих данных рендера.
package struct RenderedCacheState: Equatable, Sendable {
    /// Пары каждого чата в порядке появления (старая → новая).
    package var chatPairOrder: [String: [Int]] = [:]
    /// Сессии от самой старой к самой новой по последнему доступу.
    package var globalAccessOrder: [String] = []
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
        if state.globalAccessOrder.last == sessionID { return state }
        var next = state
        next.globalAccessOrder.removeAll { $0 == sessionID }
        next.globalAccessOrder.append(sessionID)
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
        (state.chatPairOrder[sessionID]?.max() ?? -1) + 1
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

        var pairs = next.chatPairOrder[sessionID] ?? []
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
            next.chatPairOrder[sessionID] = nil
            next.globalAccessOrder.removeAll { $0 == sessionID }
        } else {
            next.chatPairOrder[sessionID] = pairs
            next = recordAccess(sessionID: sessionID, state: next)
        }

        // Глобальный лимит: выгружаются пары самого старого чата (LRU).
        while next.totalPairs > globalLimit,
              let oldestSession = next.globalAccessOrder.first,
              var oldestPairs = next.chatPairOrder[oldestSession] {
            guard let oldest = oldestPairs.first else { break }
            oldestPairs.removeFirst()
            next.totalPairs -= 1
            evicted.append(RenderedMessageKey(sessionID: oldestSession, pairIndex: oldest))
            if oldestPairs.isEmpty {
                next.chatPairOrder[oldestSession] = nil
                next.globalAccessOrder.removeFirst()
            } else {
                next.chatPairOrder[oldestSession] = oldestPairs
            }
        }
        return (next, evicted)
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
        if let pairs = next.chatPairOrder.removeValue(forKey: sessionID) {
            for pair in pairs {
                removed.append(RenderedMessageKey(sessionID: sessionID, pairIndex: pair))
            }
            next.totalPairs -= pairs.count
        }
        next.globalAccessOrder.removeAll { $0 == sessionID }
        return (next, removed)
    }
}
