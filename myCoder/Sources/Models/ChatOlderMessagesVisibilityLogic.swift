import Foundation

/// Когда показывать блок «Загрузка старых сообщений» в чате.
///
/// Приложение стартует без выбранного чата, но `hasMoreMessages` по умолчанию
/// true — из-за этого пустой стартовый экран показывал кнопку загрузки.
enum ChatOlderMessagesVisibilityLogic {
    /// - Input: есть ли ещё страницы, число загруженных сообщений, выбран ли чат.
    /// - Output: true — блок виден.
    /// - What: прячет блок на стартовом экране и в пустом чате.
    /// - Dependencies: нет.
    static func shouldShow(hasMoreMessages: Bool,
                           messageCount: Int,
                           hasSession: Bool) -> Bool {
        hasMoreMessages && hasSession && messageCount > 0
    }
}
