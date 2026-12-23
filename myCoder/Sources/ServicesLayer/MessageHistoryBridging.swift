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
    /// - Output: true, если удаление подтверждено базой.
    /// - What: контракт удаления сообщения из истории.
    /// - Dependencies: нет.
    func deleteMessage(id: String) -> Bool
}

extension DatabaseBridge: MessageHistoryBridging {}

/// Optional ability to rank a persisted row in its exact local chat.
protocol LocalHistoryMessagePositionReading: MessageHistoryBridging {
    /// - Input: chat and message ID in the local store.
    /// - Output: its rank in history order or nil when not owned by that chat.
    /// - What: exposes the same total order used by the navigator.
    /// - Dependencies: DatabaseManager.messagePosition.
    func localMessagePosition(sessionID: String, messageID: String) -> Int?
}

extension DatabaseBridge: LocalHistoryMessagePositionReading {
    /// - Input: chat and message ID in the local store.
    /// - Output: its owning chat's stable rank, or nil.
    /// - What: reads only the row position, without loading any message parts.
    /// - Dependencies: DatabaseManager.messagePosition.
    func localMessagePosition(sessionID: String, messageID: String) -> Int? {
        AppLog.attempt("Find local history row position") {
            try db.messagePosition(sessionId: sessionID, messageID: messageID)
        } ?? nil
    }
}

/// Optional durable outcome for the chat writer, separate from history repair.
package protocol MessagePersistenceReporting: MessageHistoryBridging {
    /// - Input: снимок сообщения и id чата.
    /// - Output: подтверждение завершившейся SQLite транзакции.
    /// - What: сообщает результат записи без повторной отправки запроса модели.
    /// - Dependencies: `Message`.
    func saveMessageReportingFailure(_ message: Message, sessionId: String) -> Bool
}

extension DatabaseBridge: MessagePersistenceReporting {}


/// The durable SQLite implementation can conditionally repair an incomplete
/// snapshot. A bridge without this capability must never fall back to saveMessage.
package protocol InterruptedTurnRepairPersisting: MessageHistoryBridging {
    /// - Input: a checked partial update and the owning session.
    /// - Output: true when the stored source still matched and the update committed.
    /// - What: repairs only the unfinished state and affected text rows.
    /// - Dependencies: `InterruptedTurnStorageRepair`.
    func persistInterruptedTurnRepair(_ repair: InterruptedTurnStorageRepair, sessionId: String) -> Bool
}

extension DatabaseBridge: InterruptedTurnRepairPersisting {}

extension MessageHistoryBridging {
    /// - Input: original and transformed messages, live IDs, owning chat and synchronous recheck.
    /// - Output: none; non-durable bridges and live messages are never written.
    /// - What: attempts bounded updates for dead turns, keeping an unchanged in-memory repair path.
    /// - Dependencies: `InterruptedTurnRepairLogic.storageRepair`, `InterruptedTurnRepairPersisting`.
    package func persistInterruptedTurns(
        original: [Message], repaired: [Message], excluding liveIDs: Set<String>, sessionId: String,
        mayRepair: (String) -> Bool
    ) {
        guard let storage = self as? any InterruptedTurnRepairPersisting else { return }
        for (before, after) in zip(original, repaired) where !liveIDs.contains(before.id) {
            if let repair = InterruptedTurnRepairLogic.storageRepair(from: before, to: after), mayRepair(before.id) {
                _ = storage.persistInterruptedTurnRepair(repair, sessionId: sessionId)
            }
        }
    }
}
