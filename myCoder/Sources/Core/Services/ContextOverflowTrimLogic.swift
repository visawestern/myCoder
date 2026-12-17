import Foundation

/// Сжатие запроса при переполнении контекста (книга улучшений, п. 1.2).
///
/// Провайдер отверг запрос из-за размера контекста: сначала уменьшается
/// `max_tokens`, и только если это не помогло, из истории выбрасываются
/// старые реплики. Системные сообщения не трогаются никогда, последние
/// реплики (включая текущий вопрос) сохраняются, а на месте выброшенного
/// остаётся честная строка-пометка — модель не должна думать, что история
/// началась с середины.
package enum ContextOverflowTrimLogic {
    /// Минимум несистемных сообщений, которые остаются при любом сжатии.
    package static let minimumKept = 4
    /// Пометка на месте выброшенной истории.
    package static let omissionNote = "…earlier conversation trimmed to fit the model's context window…"

    /// - Input: сообщения запроса и сколько последних несистемных оставить.
    /// - Output: новый список или nil, если выбрасывать уже нечего.
    /// - What: системные сообщения сохраняются, из остальных остаются
    ///   последние `keepLast`, перед ними один раз ставится пометка.
    /// - Dependencies: `DirectChatMessage`.
    package static func trim(_ messages: [DirectChatMessage], keepLast: Int) -> [DirectChatMessage]? {
        let nonSystemCount = messages.filter { $0.role != "system" }.count
        let keep = max(minimumKept, keepLast)
        guard nonSystemCount > keep else { return nil }
        var result: [DirectChatMessage] = []
        var remainingToDrop = nonSystemCount - keep
        var insertedNote = false
        for message in messages {
            if message.role == "system" {
                result.append(message)
                continue
            }
            if remainingToDrop > 0 {
                remainingToDrop -= 1
                if !insertedNote {
                    result.append(DirectChatMessage(role: "system", content: omissionNote))
                    insertedNote = true
                }
                continue
            }
            result.append(message)
        }
        return result
    }

    /// - Input: сколько несистемных сообщений оставлено сейчас.
    /// - Output: сколько оставить в следующий раз (nil на минимуме).
    /// - What: следующее сжатие вдвое меньше, но не ниже `minimumKept`.
    /// - Dependencies: `minimumKept`.
    package static func nextKeepLast(current: Int) -> Int? {
        let next = current / 2
        return next >= minimumKept ? next : nil
    }
}
