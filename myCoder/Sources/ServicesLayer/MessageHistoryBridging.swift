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
    func loadMessageTail(sessionId: String, take: Int?) -> [Message]
    func messageCount(sessionId: String) -> Int
    func userMessageCountBefore(sessionId: String, index: Int) -> Int
    func loadNavigatorIndex(sessionId: String) -> [UserMessageIndexEntry]
    func loadOlderPage(
        sessionId: String,
        beforeIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool)
    func loadNewerPage(
        sessionId: String,
        afterIndex: Int,
        pageSize: Int
    ) -> (messages: [Message], hasMore: Bool)
    func loadMessageWindow(
        sessionId: String,
        messageID: String,
        before: Int,
        after: Int
    ) -> MessageWindow?
    func saveMessage(_ message: Message, sessionId: String)
    func deleteMessage(id: String)
}

extension DatabaseBridge: MessageHistoryBridging {}
