import Foundation

import MyCoderCore
import MyCoderStorage
/// Нумерация «пар» в фиде сообщений. Пара — вопрос пользователя и все
/// ответы до следующего вопроса. Каждой строке чата ставится номер пары:
/// у вопроса и его ответов он общий, поэтому кэш отрендеренных сообщений
/// может группировать строки в пары ровно так, как их считает пользователь.
package enum ChatPairIndexLogic {
    /// Построить словарь «messageID → номер пары».
    ///
    /// Вход: `messages` — сообщения фида в порядке отображения.
    /// Выход: словарь номеров пар; у сообщений до первого вопроса номер 0.
    /// Зависимости: нет (чистая функция).
    /// - Input: `messages` — [Message]
    /// - Output: [String: Int]
    /// - What: Построить словарь «messageID → номер пары».
    /// - Dependencies: `Message`
    package static func pairIndices(for messages: [Message]) -> [String: Int] {
        guard !messages.isEmpty else { return [:] }
        var result: [String: Int] = [:]
        var pair = -1
        for message in messages {
            if message.role == .user {
                pair += 1
            }
            result[message.id] = max(pair, 0)
        }
        return result
    }

    /// Стабильный ключ пары для каждой строки — ключ кэша рендера и
    /// `.equatable()` строки.
    ///
    /// - Input: `messages` — сообщения фида в порядке отображения.
    /// - Output: словарь «messageID → ключ пары».
    /// - What: ключ — хэш id вопроса, открывающего пару, а не номер пары от
    ///   верха окна. Номер сдвигался у ВСЕХ строк при каждой подгрузке
    ///   страницы сверху и при срезе головы у низа: строки переставали быть
    ///   равными и промахивались мимо кэша — вся лента заново разбирала
    ///   markdown на главном потоке (тормоза при скролле вверх, owner
    ///   2026-12-12). Строки до первого вопроса окна берут ключ от своего id:
    ///   их пара ещё не подгружена.
    /// - Dependencies: нет (чистая функция).
    package static func pairKeys(for messages: [Message]) -> [String: Int] {
        guard !messages.isEmpty else { return [:] }
        var result: [String: Int] = [:]
        result.reserveCapacity(messages.count)
        var anchor: Int?
        for message in messages {
            if message.role == .user {
                anchor = stableKey(message.id)
            }
            result[message.id] = anchor ?? stableKey(message.id)
        }
        return result
    }

    /// Детерминированный хэш строки (FNV-1a, 64 бита).
    ///
    /// - Input: строка-идентификатор.
    /// - Output: число; одинаковое для одной строки в любом запуске.
    /// - What: `hashValue` меняется между запусками, а ключу нужна
    ///   стабильность в тестах и логах.
    /// - Dependencies: нет.
    package static func stableKey(_ id: String) -> Int {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return Int(bitPattern: UInt(hash))
    }
}
