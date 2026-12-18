import Foundation

import MyCoderCore
import MyCoderStorage
/// The slice of `DatabaseBridge` that `MessageStore` needs for history paging.
///
/// Production always uses `DatabaseBridge.shared`; the protocol exists so
/// tests can drive paging/streaming branches with deterministic pages instead
/// of opening the real (potentially multi-GB) database.
///
/// `Sendable` (книга, п. 4.2): фоновая подгрузка страниц читает мост из
/// отдельной задачи, поэтому потокобезопасность моста — требование типа,
/// а не обещание в комментарии. `DatabaseBridge` её выполняет.
package protocol MessageHistoryBridging: AnyObject, Sendable {
    /// - Input: сессия и число сообщений.
    /// - Output: хвост сообщений.
    /// - What: контракт загрузки хвоста истории.
    /// - Dependencies: нет.
    func loadMessageTail(sessionId: String, take: Int?) -> [Message]
    /// - Input: сессия.
    /// - Output: число сообщений.
    /// - What: контракт подсчёта истории.
    /// - Dependencies: нет.
    func messageCount(sessionId: String) -> Int
    /// - Input: сессия и индекс.
    /// - Output: число user-сообщений до индекса.
    /// - What: контракт навигатора.
    /// - Dependencies: нет.
    func userMessageCountBefore(sessionId: String, index: Int) -> Int
    /// - Input: сессия.
    /// - Output: индекс сообщений пользователя.
    /// - What: контракт навигатора.
    /// - Dependencies: `UserMessageIndexEntry`.
    func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry]
    /// - Input: сессия, индекс, размер страницы.
    /// - Output: страница старых сообщений и признак «есть ещё».
    /// - What: контракт пагинации назад.
    /// - Dependencies: нет.
    func loadOlderPage(
        sessionId: String,
        beforeIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool)
    /// - Input: сессия, индекс, размер страницы.
    /// - Output: страница новых сообщений и признак «есть ещё».
    /// - What: контракт пагинации вперёд.
    /// - Dependencies: нет.
    func loadNewerPage(
        sessionId: String,
        afterIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool)
    /// - Input: сессия, id сообщения, before, after.
    /// - Output: окно сообщений.
    /// - What: контракт загрузки окна вокруг сообщения.
    /// - Dependencies: нет.
    func loadMessageWindow(
        sessionId: String,
        messageID: String,
        before: Int,
        after: Int
    ) -> MessageWindow?
    /// - Input: сообщение и сессия.
    /// - Output: нет.
    /// - What: контракт сохранения сообщения в историю.
    /// - Dependencies: `Message`.
    func saveMessage(_ message: Message, sessionId: String)
    /// - Input: id сообщения.
    /// - Output: нет.
    /// - What: контракт удаления сообщения из истории.
    /// - Dependencies: нет.
    func deleteMessage(id: String)
}

extension DatabaseBridge: MessageHistoryBridging {}
