import Foundation

/// Когда показывать блок «Загрузка старых сообщений» в чате.
///
/// Приложение стартует без выбранного чата, но `hasMoreMessages` по умолчанию
/// true — из-за этого пустой стартовый экран показывал кнопку загрузки.
package enum ChatOlderMessagesVisibilityLogic {
    /// - Input: флаг пагинации, глобальный индекс первой строки ленты, число
    ///   загруженных сообщений, выбран ли чат.
    /// - Output: true — блок виден.
    /// - What: прячет блок на стартовом экране, в пустом чате и когда первая
    ///   загруженная строка — это первое сообщение сессии (индекс 0).
    /// - Dependencies: `ChatHistoryWindowLogic`.
    package static func shouldShow(hasMoreMessages: Bool,
                           windowStart: Int?,
                           messageCount: Int,
                           hasSession: Bool) -> Bool {
        guard hasSession, messageCount > 0 else { return false }
        return ChatHistoryWindowLogic.hasOlderMessages(
            windowStart: windowStart,
            fallback: hasMoreMessages
        )
    }
}
