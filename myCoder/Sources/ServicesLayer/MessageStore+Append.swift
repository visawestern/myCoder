import Foundation
import MyCoderCore
import MyCoderStorage

extension MessageStore {
    /// - Input: сообщение.
    /// - Output: нет; сообщение в ленте текущей сессии и в базе.
    /// - What: короткая форма для видимого чата.
    /// - Dependencies: `append(_:to:)`, `currentSessionID`.
    package func append(_ message: Message) {
        append(message, to: currentSessionID)
    }

    /// Append to a specific session. Streaming routes capture their session
    /// before the first await and always write there.
    /// - Input: сообщение и id сессии, захваченный до первого await.
    /// - Output: нет; лента сессии растёт, сообщение сохранено в базе (кроме ленты без
    ///   сессии, о чём пишется в лог).
    /// - What: пустой ленте ставит глобальный индекс первой строки, обновляет индекс
    ///   навигатора для сообщений пользователя и обрезает голову ленты.
    /// - Dependencies: `ChatHistoryWindowLogic`, `UserMessageIndexLogic.appending`,
    ///   `prune(_:)`, `dbBridge.saveMessage`, `refreshStreamingSessions`.
    package func append(_ message: Message, to sessionID: String?) {
        append(message, to: sessionID, recordingLocalPreparation: nil)
    }

    /// - Input: same existing append and optional passive local observation.
    /// - Output: normal append with evidence only if actually owned after notification.
    /// - What: no extra publication/write and no change to active append admission.
    /// - Dependencies: original append path and exact post-publication feed bytes.
    package func append(_ original: Message, to sessionID: String?,
                        recordingLocalPreparation: RecordedLocalPreparationRowWrite?) {
        let key = sessionID ?? ""
        // S11: фоновый чат не на экране — его строки не перерисовывают
        // видимую ленту (и не дёргают её прокрутку). Индикаторы в сайдбаре
        // обновляются через `streamingSessionIDs`.
        if key == visibleKey { objectWillChange.send() }
        var feed = feeds[key] ?? SessionFeed()
        // Первая строка пустой ленты получает реальный глобальный индекс:
        // всё, что уже сохранено в БД, лежит выше неё. В новом чате индекс 0,
        // поэтому «Загрузка старых сообщений» над первым сообщением больше не
        // появляется (owner bug 2026-12-05).
        if feed.messages.isEmpty {
            feed.passiveLocalHistoryCompletion = nil
            feed.windowStart = ChatHistoryWindowLogic.firstRowIndexAfterAppend(
                storedCountBeforeAppend: dbBridge.messageCount(sessionId: key)
            )
            feed.hasMoreMessages = ChatHistoryWindowLogic.hasOlderMessages(
                windowStart: feed.windowStart,
                fallback: feed.hasMoreMessages
            )
        }
        var message = original
        if let recordingLocalPreparation {
            let actualKey = feeds.keys.first { $0 == key }
            recordingLocalPreparation.record(into: &message, sessionID: key, actualFeedKey: actualKey, allowingNewFeed: true)
        }
        feed.messages.append(message)
        // Keep the session-wide navigator list in sync without re-querying the
        // database on every streamed chunk.
        if message.role == .user {
            if key == currentSessionID { invalidateOpeningNavigatorSnapshot() }
            feed.navigatorIndex = UserMessageIndexLogic.appending(
                message,
                to: feed.navigatorIndex
            )
        }
        feeds[key] = feed
        prune(key)

        if key.isEmpty {
            AppLog.append("❌ MessageStore.append: currentSessionID is nil, message \(message.id) not saved")
        } else {
            AppLog.append("📝 MessageStore.append: saving message \(message.id) to session \(key)")
            saveHistoryMessage(message, sessionID: key)
        }
        refreshStreamingSessions()
    }
}
