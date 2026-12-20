import Foundation

import MyCoderCore
import MyCoderStorage

extension MessageStore {
    // MARK: - Cross-session access

    /// Messages of any loaded session, whether or not it is on screen.
    /// - Input: id сессии (nil — лента без сессии).
    /// - Output: сообщения загруженной ленты этой сессии или пустой массив.
    /// - What: чтение без побочных эффектов, лента может быть не на экране.
    /// - Dependencies: `feeds`.
    package func messages(in sessionID: String?) -> [Message] {
        feeds[sessionID ?? ""]?.messages ?? []
    }

    /// One message by id across every loaded session. A running turn must use
    /// this instead of the visible feed: the user may have switched chats.
    /// - Input: id сообщения.
    /// - Output: сообщение из любой загруженной ленты или nil.
    /// - What: перебор всех лент; видимая лента для этого не годится.
    /// - Dependencies: `feeds`.
    package func message(id: String) -> Message? {
        for feed in feeds.values {
            if let message = feed.messages.first(where: { $0.id == id }) {
                return message
            }
        }
        return nil
    }

    /// Session that owns a message. Streaming callbacks identify their turn by
    /// message id and must resolve the chat from it, because the visible feed
    /// may be a different conversation.
    /// - Input: id сообщения.
    /// - Output: id сессии, в ленте которой оно лежит, или nil.
    /// - What: по нему стриминговые колбэки находят свой чат.
    /// - Dependencies: `feeds`.
    package func sessionID(owningMessageID: String) -> String? {
        feeds.first(where: { $0.value.messages.contains { $0.id == owningMessageID } })?.key
    }

    /// - Input: exact stored-result receipt and presentation ownership.
    /// - Output: a result only while the same visible tool snapshot is current.
    /// - What: reads from the injected database and never uses a call-ID cache or a writer.
    /// - Dependencies: `canReadVisibleToolResult`, `getOwnedToolResult`.
    @MainActor
    package func visibleToolResult(messageID: String, receipt: ToolResultReadReceipt,
                                   sessionID: String, visitID: UUID, ownedBy bridge: DatabaseBridge) -> String? {
        guard canReadVisibleToolResult(messageID: messageID, receipt: receipt,
                                       sessionID: sessionID, visitID: visitID, ownedBy: bridge) else { return nil }
        let part = receipt.part
        let result = AppLog.attempt("Read visible tool result") {
            try bridge.db.getOwnedToolResult(partID: part.recordID, callID: part.callID, toolName: part.toolName,
                                            messageID: messageID, sessionID: sessionID)
        } ?? nil
        guard canReadVisibleToolResult(messageID: messageID, receipt: receipt,
                                       sessionID: sessionID, visitID: visitID, ownedBy: bridge) else { return nil }
        return result
    }

    /// - Input: the same receipt/scope as the read.
    /// - Output: true only for the current owner, visit and exact eligible part.
    /// - What: checks the source again after the read rather than accepting stale result bytes.
    /// - Dependencies: `exportSnapshot`, `ToolResultReadLogic`.
    @MainActor
    private func canReadVisibleToolResult(messageID: String, receipt: ToolResultReadReceipt,
                                         sessionID: String, visitID: UUID, ownedBy bridge: DatabaseBridge) -> Bool {
        guard !Task.isCancelled, !sessionID.isEmpty,
              currentSessionID == sessionID, partsHydrationVisitID == visitID,
              let message = exportSnapshot(ownedBy: bridge)?.first(where: { $0.id == messageID }),
              message.liteToolResultSnapshotID == receipt.snapshotID else { return false }
        return ToolResultReadLogic.eligibleParts(in: message)[receipt.part.callID] == receipt.part
    }

    /// Whether the session already has a loaded feed (cached, not necessarily
    /// shown). Selecting such a chat must not re-read and replace its history:
    /// a background stream may be ahead of the last database write.
    /// - Input: id сессии.
    /// - Output: true, если у сессии уже есть непустая лента в памяти.
    /// - What: защищает фоновый стрим от перечитывания истории из базы.
    /// - Dependencies: `feeds`.
    package func hasLoadedMessages(sessionID: String) -> Bool {
        !(feeds[sessionID]?.messages.isEmpty ?? true)
    }
}
