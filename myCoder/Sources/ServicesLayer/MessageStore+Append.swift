import Foundation
import MyCoderCore
import MyCoderStorage

/// Persistence and queue acknowledgement are separate facts.
package enum QueuedUserAppendOutcome: Equatable {
    case notCommitted, committedAndAcknowledged, committedWithoutAcknowledgement
}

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
        appendToFeed(original, to: sessionID, recordingLocalPreparation: recordingLocalPreparation,
                     storedCountBeforeCommittedAppend: nil)
    }

    /// - Input: exact saved queue item, current non-consuming claim and acknowledgement callbacks.
    /// - Output: explicit persistence/acknowledgement outcome, never a model send.
    /// - What: commit before queue removal and before feed publication, then publish once without a second write.
    /// - Dependencies: DatabaseBridge.commitNewQueuedHuman and original append feed logic.
    package func appendQueuedUserAfterCommit(_ message: Message, scope: OrdinaryStoredHistoryScope,
                                             composerOwner: ComposerLaunchStorageWitness? = nil,
                                             expectedTaskSettlement: QueuedExpectedTaskSettlement? = nil,
                                             isClaimCurrent: () -> Bool, acknowledge: () -> Bool) -> QueuedUserAppendOutcome {
        let sessionID = scope.owner.sessionID
        guard let bridge = dbBridge as? DatabaseBridge,
              !messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) }),
              isClaimCurrent() else { return .notCommitted }
        let receipt: QueuedHumanAppendReceipt
        do { receipt = try bridge.commitNewQueuedHuman(message, scope: scope, composerOwner: composerOwner,
            expectedTaskSettlement: expectedTaskSettlement) }
        catch {
            AppLog.reportFailure("Commit queued human chat row", error: error)
            return .notCommitted
        }
        guard receipt.expectedTaskID == expectedTaskSettlement?.expected.id else { return .committedWithoutAcknowledgement }
        /// - Input: retained message, receipt and optional expected-task settlement.
        /// - Output: whether its exact committed owner, human and task image remain current.
        /// - What: withhold feed/model admission after replacement by a synchronous callback.
        /// - Dependencies: DatabaseBridge committed queued settlement proof.
        func settlementCurrent() -> Bool {
            guard let expectedTaskSettlement else { return true }
            do { return try bridge.isCommittedQueuedSettlementCurrent(message, receipt: receipt, settlement: expectedTaskSettlement) }
            catch { return false }
        }
        guard settlementCurrent() else { return .committedWithoutAcknowledgement }
        let acknowledged = acknowledge()
        guard settlementCurrent() else { return .committedWithoutAcknowledgement }
        if let composerOwner {
            // A replacement after the commit cannot receive a stale feed publication.
            do { guard try bridge.db.isComposerLaunchStorageCurrent(composerOwner) else { return .committedWithoutAcknowledgement } }
            catch { return .committedWithoutAcknowledgement }
        }
        // No generic re-save. If the queue claim unexpectedly vanished after
        // commit, retain the durable human row and explicitly hold the send.
        if !messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) }) {
            let admission: (@MainActor () -> Bool)?
            if expectedTaskSettlement == nil {
                admission = nil
            } else {
                admission = { @MainActor in settlementCurrent() }
            }
            appendToFeed(message, to: sessionID, recordingLocalPreparation: nil,
                         storedCountBeforeCommittedAppend: receipt.storedCountBeforeAppend,
                         afterNotificationAdmission: admission)
        }
        if expectedTaskSettlement != nil {
            guard settlementCurrent(), messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) })
            else { return .committedWithoutAcknowledgement }
        }
        return acknowledged ? .committedAndAcknowledged : .committedWithoutAcknowledgement
    }

    /// - Input: actual atomically committed system review note and exact originating phase check.
    /// - Output: whether it was safely published once in the correct feed.
    /// - What: do not re-save; recheck after objectWillChange before mutating the feed.
    ///   If the newest DB suffix or phase changed, defer display to the normal reload.
    /// - Dependencies: committed note receipt and existing feed-only append path.
    package func publishCommittedTaskGuidanceReviewNote(_ message: Message, receipt: CommittedTaskGuidanceReviewNote,
        ownerCurrent: @escaping @MainActor () -> Bool) -> Bool {
        let sessionID = receipt.owner.sessionID
        guard let bridge = dbBridge as? DatabaseBridge,
              message.id.utf8.elementsEqual(receipt.messageID.utf8), message.role == .system
        else { return false }
        /// - Input: original owner's live callback and the actual committed note receipt.
        /// - Output: true only for its still-current newest note and original phase.
        /// - What: reuse the same read check after synchronous notifications.
        /// - Dependencies: committed note storage proof and exact owner callback.
        func admitsFeed() -> Bool {
            guard ownerCurrent() else { return false }
            do { return try bridge.db.isCommittedTaskGuidanceReviewNoteCurrent(receipt, body: message.content) }
            catch { return false }
        }
        guard admitsFeed() else { return false }
        if messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) }) {
            return true
        }
        appendToFeed(message, to: sessionID, recordingLocalPreparation: nil,
            storedCountBeforeCommittedAppend: receipt.storedCountBeforeAppend,
            afterNotificationAdmission: {
                admitsFeed() && !self.messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) })
            })
        return admitsFeed() && messages(in: sessionID).contains(where: { $0.id.utf8.elementsEqual(message.id.utf8) })
    }

    /// - Input: ordinary append or already committed fresh queue row.
    /// - Output: same session feed publication and applicable single persistence.
    /// - What: committed rows use pre-insert count and never write twice.
    /// - Dependencies: SessionFeed, history writer, navigator.
    private func appendToFeed(_ original: Message, to sessionID: String?,
                              recordingLocalPreparation: RecordedLocalPreparationRowWrite?,
                              storedCountBeforeCommittedAppend: Int?,
                              afterNotificationAdmission: (@MainActor () -> Bool)? = nil) {
        let key = sessionID ?? ""
        // S11: фоновый чат не на экране — его строки не перерисовывают
        // видимую ленту (и не дёргают её прокрутку). Индикаторы в сайдбаре
        // обновляются через `streamingSessionIDs`.
        if key == visibleKey { objectWillChange.send() }
        guard afterNotificationAdmission?() != false else { return }
        var feed = feeds[key] ?? SessionFeed()
        // Первая строка пустой ленты получает реальный глобальный индекс:
        // всё, что уже сохранено в БД, лежит выше неё. В новом чате индекс 0,
        // поэтому «Загрузка старых сообщений» над первым сообщением больше не
        // появляется (owner bug 2026-12-05).
        if feed.messages.isEmpty {
            feed.passiveLocalHistoryCompletion = nil
            feed.windowStart = ChatHistoryWindowLogic.firstRowIndexAfterAppend(
                storedCountBeforeAppend: storedCountBeforeCommittedAppend ?? dbBridge.messageCount(sessionId: key)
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
        } else if storedCountBeforeCommittedAppend == nil {
            AppLog.append("📝 MessageStore.append: saving message \(message.id) to session \(key)")
            saveHistoryMessage(message, sessionID: key)
        }
        refreshStreamingSessions()
    }
}
