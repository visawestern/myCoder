import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
package class MessageQueue: ObservableObject {
    /// - Input: persisted tasks of the selected session and its message type.
    /// - Output: whether at least one lost inline directive was restored.
    /// - What: rebuilds the in-memory queue once per task, retaining attachments.
    /// - Dependencies: ExpectedTask and enqueue.
    package func restoreInline(_ tasks: [ExpectedTask], type: MessageType) -> Bool {
        var restored = false
        for task in tasks where task.status == .queuedInline {
            restored = enqueue(text: task.text, files: task.files, images: task.images, type: type,
                               sessionID: task.sessionID, expectedTaskID: task.id) || restored
        }
        return restored
    }

    @Published package var pendingMessages: [QueuedMessage] = []
    // @Published observers can re-enter before enqueue/settlement has finished.
    // Only the original synchronous publication may release its task reservation.
    private var expectedTaskPublications: Set<UUID> = []

    /// - Input: expected-task IDs being enqueued or settled and the synchronous publication.
    /// - Output: original publication result.
    /// - What: nested observers cannot restore the same task before queue/task state agrees.
    /// - Dependencies: the queue's in-memory reservations.
    private func withExpectedTaskPublications<T>(_ ids: [UUID], _ body: () -> T) -> T {
        let inserted = ids.filter { expectedTaskPublications.insert($0).inserted }
        defer { for id in inserted { expectedTaskPublications.remove(id) } }
        return body()
    }
    /// While paused, completions do not auto-drain the queue. Force-send uses
    /// this so the interrupted turn cannot start the next item concurrently.
    @Published package private(set) var isPaused = false

    private var onProcess: ((QueuedMessage) -> Void)?
    private var mayProcess: ((QueuedMessage) -> Bool)?
    private var waitsForAdmission = false
    package struct ProcessingClaim: Equatable {
        package let itemID: UUID
        let nonce = UUID()
    }
    private var activeProcessingClaim: ProcessingClaim?
    private var processingAcknowledged = false
    // The human row exists, but its in-memory queue acknowledgement was lost.
    // Never automatically send the same item again; explicit removal is allowed.
    private var committedWithoutAcknowledgementIDs: Set<UUID> = []
    private var forcedProcessingClaim: ProcessingClaim?
    /// P1 (ревью 2026-12-13): сообщение ушло из очереди БЕЗ отправки
    /// (крестик на карточке, Stop). Владелец закрывает по нему ожидаемую
    /// задачу директивы, иначе она остаётся `queuedInline` и при следующей
    /// переоценке встаёт в очередь снова.
    private var onDiscard: ((QueuedMessage) -> Void)?
    
    package init() {}
    
    package var isEmpty: Bool {
        pendingMessages.isEmpty
    }
    
    /// - Input: Optional dequeue admission and the processing callback.
    /// - Output: No result.
    /// - What: Keep held queue items intact until the exact target may start.
    /// - Dependencies: `onProcess`.
    package func setOnProcess(mayProcess: ((QueuedMessage) -> Bool)? = nil, waitsForAdmission: Bool = false,
                              _ handler: @escaping (QueuedMessage) -> Void) {
        self.mayProcess = mayProcess
        self.waitsForAdmission = waitsForAdmission
        onProcess = handler
    }

    /// - Input: Item ID synchronously handed to the claimed handler.
    /// - Output: Fresh identity for this particular processing attempt.
    /// - What: An older callback cannot borrow a later claim of the same queue item.
    /// - Dependencies: activeProcessingClaim.
    package func processingClaim(for id: UUID) -> ProcessingClaim? {
        guard activeProcessingClaim?.itemID == id else { return nil }
        return activeProcessingClaim
    }

    /// - Input: Exact existing processing nonce, without consuming it.
    /// - Output: Whether this same pending item can still be acknowledged.
    /// - What: Check before the atomic SQLite insert; no removal, task status or POST.
    /// - Dependencies: activeProcessingClaim, pendingMessages.
    package func canAcknowledgeProcessing(_ claim: ProcessingClaim) -> Bool {
        activeProcessingClaim == claim && !processingAcknowledged
            && !committedWithoutAcknowledgementIDs.contains(claim.itemID)
            && pendingMessages.contains { $0.id == claim.itemID }
    }

    /// - Input: Exact saved queue item and its actual new human row/scope.
    /// - Output: Distinct storage and acknowledgement outcomes; no model send.
    /// - What: Consume only after the owner-bound row commits; never publish or write it twice.
    /// - Dependencies: MessageStore.appendQueuedUserAfterCommit and ExpectedTaskStore.
    @MainActor package func appendCommittedQueuedUser(_ message: Message, item: QueuedMessage,
        claim: ProcessingClaim, scope: OrdinaryStoredHistoryScope, history: MessageStore,
        expectedTasks: ExpectedTaskStore) -> QueuedUserAppendOutcome {
        guard item.id == claim.itemID, message.content.utf8.elementsEqual(item.text.utf8),
              let savedChatID = item.savedChatID, savedChatID.utf8.elementsEqual(scope.owner.sessionID.utf8)
        else { return .notCommitted }
        let settlement: QueuedExpectedTaskSettlement?
        if item.expectedTaskID != nil {
            guard let database = history.dbBridge as? DatabaseBridge,
                  expectedTasks.ownsDatabase(database),
                  let task = expectedTasks.exactQueuedDirective(item),
                  let prepared = QueuedExpectedTaskSettlement(task: task, scope: scope, database: database.db)
            else { return .notCommitted }
            settlement = prepared
        } else { settlement = nil }
        return withExpectedTaskPublications(item.expectedTaskID.map { [$0] } ?? []) {
            let outcome = history.appendQueuedUserAfterCommit(message, scope: scope,
                expectedTaskSettlement: settlement, isClaimCurrent: { canAcknowledgeProcessing(claim) }, acknowledge: {
                    let acknowledged = acknowledgeProcessing(claim)
                    if let settlement {
                        let published = expectedTasks.publishCommittedQueuedSettlement(settlement)
                        return acknowledged && published
                    }
                    return acknowledged
                })
            holdCommittedWithoutAcknowledgement(claim, outcome: outcome)
            return outcome
        }
    }

    /// - Input: Exact item nonce and the persistence outcome returned by MessageStore.
    /// - Output: None; only the already-committed pending item is retained and denied.
    /// - What: A lost acknowledgement may not trigger automatic or forced duplicate append.
    /// - Dependencies: pendingMessages, committedWithoutAcknowledgementIDs.
    package func holdCommittedWithoutAcknowledgement(_ claim: ProcessingClaim, outcome: QueuedUserAppendOutcome) {
        guard outcome == .committedWithoutAcknowledgement,
              pendingMessages.contains(where: { $0.id == claim.itemID }) else { return }
        committedWithoutAcknowledgementIDs.insert(claim.itemID)
    }

    /// - Input: Identity of the exact reserved queue item after send admission.
    /// - Output: True once, only while that item still exists and owns the processing claim.
    /// - What: Remove neither draft nor expected-task intake before actual admission.
    /// - Dependencies: pendingMessages, processingID.
    package func acknowledgeProcessing(_ claim: ProcessingClaim) -> Bool {
        guard canAcknowledgeProcessing(claim),
              let index = pendingMessages.firstIndex(where: { $0.id == claim.itemID }) else { return false }
        processingAcknowledged = true
        pendingMessages.remove(at: index)
        return true
    }

    /// - Input: The original asynchronous handler's reserved item ID.
    /// - Output: True if admitted or explicitly withdrawn; false when still retained.
    /// - What: Release only its processing claim; a failed admission retains the exact pending item.
    /// - Dependencies: activeProcessingClaim, processingAcknowledged.
    @discardableResult package func finishProcessing(_ claim: ProcessingClaim) -> Bool {
        guard activeProcessingClaim == claim else { return false }
        let advance = processingAcknowledged || !pendingMessages.contains(where: { $0.id == claim.itemID })
        activeProcessingClaim = nil
        processingAcknowledged = false
        if forcedProcessingClaim == claim {
            forcedProcessingClaim = nil
            resume()
        }
        return advance
    }

    /// Подписка на сообщения, снятые из очереди без отправки.
    ///
    /// - Input: обработчик снятого сообщения.
    /// - Output: нет.
    /// - What: вызывается из `cancelPending(at:)` и `cancelAll()` для каждого
    ///   снятого сообщения; `remove(id:)` его не вызывает — там вызывающий
    ///   сам решает, отправлено сообщение (force-send) или ушло в редактор.
    /// - Dependencies: нет.
    package func setOnDiscard(_ handler: @escaping (QueuedMessage) -> Void) {
        onDiscard = handler
    }
    
    /// - Input: текст, файлы, изображения, тип, id сессии и ожидаемой задачи, время постановки.
    /// - Output: нет.
    /// - What: создаёт QueuedMessage и кладёт его в очередь.
    /// - Dependencies: `QueuedMessage`, `pendingMessages`.
    @discardableResult
    package func enqueue(
        text: String,
        files: [FileInfo] = [],
        images: [ClipboardImage] = [],
        type: MessageType,
        sessionID: String? = nil,
        expectedTaskID: UUID? = nil,
        queuedSince: TurnTimeline.QueueStart = .init()
    ) -> Bool {
        if let expectedTaskID {
            guard !expectedTaskPublications.contains(expectedTaskID),
                  !pendingMessages.contains(where: { $0.expectedTaskID == expectedTaskID }) else { return false }
        }
        let msg = QueuedMessage(
            text: text,
            files: files,
            images: images,
            type: type,
            sessionID: sessionID,
            expectedTaskID: expectedTaskID,
            queuedSince: queuedSince
        )
        return withExpectedTaskPublications(expectedTaskID.map { [$0] } ?? []) {
            pendingMessages.append(msg)
            return true
        }
    }
    
    /// - Input: Original queue claim after its exact outer reservation has been released.
    /// - Output: True if admitted or the original item was explicitly withdrawn; false if retained.
    /// - What: A stale revoked nonce cannot mutate a successor. Explicit withdrawal can wake a different
    ///   item once the old reservation drains; the caller must recheck its captured owner and queue admission.
    /// - Dependencies: finishProcessing, exact pending identity.
    package func finishProcessingAfterReservationRelease(_ claim: ProcessingClaim) -> Bool {
        finishProcessing(claim) || committedWithoutAcknowledgementIDs.contains(claim.itemID)
            || !pendingMessages.contains(where: { $0.id == claim.itemID })
    }

    /// - Input: automatic text, preparation state, mode, plausible owners and the immediate-send callback.
    /// - Output: none.
    /// - What: while another turn prepares, queue only the automatic text in its own chat; otherwise send it now.
    /// - Dependencies: `enqueue`, `MessageType`.
    @MainActor
    package func admitAutomaticSend(
        _ text: String,
        isCompilingContext: Bool,
        mode: AgentMode,
        currentSessionID: String?,
        selectedSessionID: String?,
        sendNow: @MainActor (String) -> Void
    ) {
        if isCompilingContext {
            enqueue(
                text: text, type: MessageType(from: mode),
                sessionID: currentSessionID ?? selectedSessionID
            )
            return
        }
        sendNow(text)
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: Send the first admitted item; retain pending, held items in their original order.
    /// - Dependencies: `onProcess`, `pendingMessages`, `isPaused`.
    package func processNext() {
        guard !isPaused, activeProcessingClaim == nil, let handler = onProcess,
              let index = pendingMessages.firstIndex(where: {
                  !committedWithoutAcknowledgementIDs.contains($0.id) && mayProcess?($0) != false
              }) else { return }
        let next = pendingMessages[index]
        if waitsForAdmission {
            activeProcessingClaim = .init(itemID: next.id)
            processingAcknowledged = false
            handler(next)
        } else {
            withExpectedTaskPublications(next.expectedTaskID.map { [$0] } ?? []) {
                pendingMessages.remove(at: index)
                handler(next)
            }
        }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: ставит очередь на паузу.
    /// - Dependencies: `isPaused`.
    package func pause() {
        isPaused = true
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: снимает паузу.
    /// - Dependencies: `isPaused`.
    package func resume() {
        isPaused = false
    }

    /// - Input: Exact queue item removed before acknowledgement.
    /// - Output: True if a live unacknowledged processing claim was retired.
    /// - What: A user withdrawal immediately revokes the nonce; late handlers cannot append or stall the queue.
    /// - Dependencies: activeProcessingClaim, forcedProcessingClaim.
    private func revokeUnacknowledgedProcessing(for id: UUID) -> Bool {
        guard let claim = activeProcessingClaim, claim.itemID == id, !processingAcknowledged else { return false }
        activeProcessingClaim = nil
        processingAcknowledged = false
        if forcedProcessingClaim == claim {
            forcedProcessingClaim = nil
            resume()
        }
        return true
    }

    @discardableResult
    /// - Input: id.
    /// - Output: удалённое сообщение или nil.
    /// - What: удаляет по id.
    /// - Dependencies: `pendingMessages`.
    package func remove(id: UUID) -> QueuedMessage? {
        guard let index = pendingMessages.firstIndex(where: { $0.id == id }) else { return nil }
        _ = revokeUnacknowledgedProcessing(for: id)
        committedWithoutAcknowledgementIDs.remove(id)
        return pendingMessages.remove(at: index)
    }
    
    /// - Input: exact queued item and the intended final directive status.
    /// - Output: removed item or nil if it is already absent.
    /// - What: removal and task settlement share one synchronous publication reservation.
    /// - Dependencies: remove, ExpectedTaskStore.settleQueuedDirective.
    @discardableResult
    @MainActor package func removeSettlingDirective(id: UUID, store: ExpectedTaskStore,
        status: ExpectedTask.Status) -> QueuedMessage? {
        guard let item = pendingMessages.first(where: { $0.id == id }) else { return nil }
        return withExpectedTaskPublications(item.expectedTaskID.map { [$0] } ?? []) {
            guard store.settleQueuedDirective(item, as: status) else { return nil }
            return remove(id: id)
        }
    }

    /// - Input: индекс.
    /// - Output: нет.
    /// - What: удаляет по индексу и уведомляет onDiscard.
    /// - Dependencies: `pendingMessages`, `onDiscard`.
    package func cancelPending(at index: Int) {
        guard index >= 0 && index < pendingMessages.count else { return }
        cancelPending(id: pendingMessages[index].id)
    }
    
    /// Снять сообщение очереди по id (крестик на карточке).
    ///
    /// - Input: id сообщения.
    /// - Output: нет; неизвестный id — без изменений.
    /// - What: ревью 2026-12-13. Карточки снимали сообщение по индексу,
    ///   запомненному при отрисовке; если очередь успевала сдвинуться (первое
    ///   сообщение ушло в работу), крестик снимал соседнее сообщение.
    /// - Dependencies: `onDiscard`.
    package func cancelPending(id: UUID) {
        let wasClaimed = activeProcessingClaim?.itemID == id && !processingAcknowledged
        guard let item = pendingMessages.first(where: { $0.id == id }) else { return }
        let didRemove = withExpectedTaskPublications(item.expectedTaskID.map { [$0] } ?? []) {
            guard let removed = remove(id: id) else { return false }
            onDiscard?(removed)
            return true
        }
        if didRemove, wasClaimed { processNext() }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает очередь и уведомляет onDiscard по каждому.
    /// - Dependencies: `pendingMessages`, `onDiscard`.
    package func cancelAll() {
        let removed = pendingMessages
        withExpectedTaskPublications(removed.compactMap(\.expectedTaskID)) {
            if let claim = activeProcessingClaim { _ = revokeUnacknowledgedProcessing(for: claim.itemID) }
            committedWithoutAcknowledgementIDs.removeAll()
            pendingMessages.removeAll()
            removed.forEach { onDiscard?($0) }
        }
    }
}

extension ExpectedTaskStore {
    /// Закрыть ожидаемую задачу, чья директива ушла из очереди.
    ///
    /// - Input: снятое сообщение очереди; итоговый статус (`.done` — ушло
    ///   на отправку вне очереди, `.cancelled` — снято или перенесено в
    ///   редактор).
    /// - Output: нет.
    /// - What: P1 (ревью 2026-12-13). Force-send, крестик, Stop и
    ///   «Редактировать» убирали директиву из очереди, но задача оставалась
    ///   `queuedInline`; `reevaluateDeferredExpectedTasks` (он вызывается и
    ///   из Stop) ставил её в очередь снова — директива уходила второй раз.
    /// - Dependencies: `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    @MainActor
    @discardableResult
    package func settleQueuedDirective(_ queued: QueuedMessage, as status: ExpectedTask.Status) -> Bool {
        guard queued.expectedTaskID != nil else { return true }
        guard let task = exactQueuedDirective(queued),
              ExpectedTaskStatusLogic.canTransition(from: task.status, to: status) else { return false }
        return update(id: task.id, sessionID: task.sessionID, expected: task) { stored in
            _ = ExpectedTaskStatusLogic.transition(&stored, to: status)
        }
    }

    /// - Input: the actual queued item and immutable persisted directive.
    /// - Output: original active queued task only if all retained input bytes agree.
    /// - What: a forged/mismatched queue item cannot consume another directive.
    /// - Dependencies: exact owner, file and image identities.
    @MainActor package func exactQueuedDirective(_ queued: QueuedMessage) -> ExpectedTask? {
        guard let taskID = queued.expectedTaskID, let sessionID = queued.savedChatID,
              let current = tasks(for: sessionID).first(where: { $0.id == taskID }),
              current.sessionID.utf8.elementsEqual(sessionID.utf8),
              current.text.utf8.elementsEqual(queued.text.utf8), current.status == .queuedInline,
              current.files.count == queued.files.count, current.images.count == queued.images.count,
              zip(current.files, queued.files).allSatisfy({ old, item in
                  old.name.utf8.elementsEqual(item.name.utf8) && old.type == item.type
                      && ((old.path == nil && item.path == nil)
                          || (old.path.map { Data($0.utf8) } == item.path.map { Data($0.utf8) }))
              }),
              zip(current.images, queued.images).allSatisfy({ old, item in
                  old.base64.utf8.elementsEqual(item.base64.utf8) && old.mimeType.utf8.elementsEqual(item.mimeType.utf8)
              }) else { return nil }
        return current
    }
}

extension MessageQueue {
    /// - Input: Explicit force-selected queue ID and the exact old-stop callback.
    /// - Output: A new forced claim, not removal or an expected-task outcome.
    /// - What: Preserve the exact item until preappend admission; an acknowledged old handler
    ///   cannot interfere with the new forced claim, even if it finishes after Stop.
    /// - Dependencies: activeProcessingClaim, pendingMessages, pause.
    @MainActor package func reserveForcedProcessing(id: UUID, stop: () -> Void) -> ProcessingClaim? {
        guard !committedWithoutAcknowledgementIDs.contains(id),
              (activeProcessingClaim == nil || processingAcknowledged), pendingMessages.contains(where: { $0.id == id })
        else { return nil }
        let claim = ProcessingClaim(itemID: id)
        activeProcessingClaim = claim
        forcedProcessingClaim = claim
        processingAcknowledged = false
        pause()
        stop()
        return claim
    }

    /// - Input: queued ID, directive store and callback to interrupt the previous turn.
    /// - Output: false if the message has already left the queue.
    /// - What: finish the directive before Stop can restore pending messages.
    /// - Dependencies: ExpectedTaskStore, remove and pause.
    @MainActor
    package func beginForcedSend(id: UUID, store: ExpectedTaskStore, stop: () -> Void) -> Bool {
        guard !committedWithoutAcknowledgementIDs.contains(id),
              (activeProcessingClaim == nil || processingAcknowledged), pendingMessages.contains(where: { $0.id == id }) else { return false }
        let wasPaused = isPaused
        pause()
        guard removeSettlingDirective(id: id, store: store, status: .done) != nil else {
            if !wasPaused { resume() }
            return false
        }
        stop()
        return true
    }
}
