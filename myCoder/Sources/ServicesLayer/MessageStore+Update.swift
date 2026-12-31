import Foundation
import MyCoderCore

private enum MessageUpdateSlot {
    case rendered(Int)
    case detached(Int)

    var isDetached: Bool {
        if case .detached = self { return true }
        return false
    }
}

private struct MessageUpdateOrigin {
    let sessionID: String
    let slot: MessageUpdateSlot
    let id: String
    let timestamp: Date
    let role: MessageRole
    let wasStreaming: Bool

    init(sessionID: String, slot: MessageUpdateSlot, message: Message) {
        self.sessionID = sessionID
        self.slot = slot
        id = message.id
        timestamp = message.timestamp
        role = message.role
        wasStreaming = message.isStreaming
    }
}

extension MessageStore {
    /// - Input: originating turn, its live phase owner and any unflushed text.
    /// - Output: whether that exact reply was persisted and cancellation retained ownership.
    /// - What: commit the interrupted row before observers can start a retry on the same ID.
    /// - Dependencies: deliverTerminalAssistantReply, MessageResponseMergeLogic.
    @MainActor @discardableResult
    package func stopAssistantReply(for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                                    streamingText: String, placeholder: String,
                                    finish: (TurnPhaseCenter.Turn) -> Bool) -> Bool {
        guard !phases.isOrdinaryTerminalReserved(turn) else { return false }
        return deliverTerminalAssistantReply(for: turn, phases: phases, finish: finish) { row in
            row.pendingApprovals.removeAll()
            if row.reasoningStartedAt != nil, row.reasoningEndedAt == nil { row.reasoningEndedAt = Date() }
            MessageResponseMergeLogic.finalizeStoppedResponse(
                &row, streamingText: streamingText, placeholder: placeholder)
        }
    }


    /// - Input: exact still-live attempt and its host failure, plus an optional separately proved CAS.
    /// - Output: whether its empty in-memory shell stopped streaming.
    /// - What: do not enqueue a generic DB write for a possibly replaced storage owner.
    ///   Keep other feeds and successor turns intact, including detached stream rows.
    /// - Dependencies: exact feed origin, phase gate, synchronous publication recheck.
    @MainActor @discardableResult
    package func retireUnsentPointAssistantShell(for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                                                reason: String, persist: () -> Void) -> Bool {
        guard phases.isActive(turn), let id = turn.assistantID, let session = turn.sessionID,
              let origin = uniqueMessageUpdate(id: id, in: session), origin.role == .assistant,
              ordinaryWireBinding(sessionID: session, assistantID: id) == nil
        else { return false }
        if session.utf8.elementsEqual(visibleKey.utf8) { objectWillChange.send() }
        guard phases.isActive(turn), let slot = findCurrentMessageUpdate(origin),
              ordinaryWireBinding(sessionID: session, assistantID: id) == nil,
              let feed = feeds[session] else { return false }
        var row: Message
        switch slot {
        case .rendered(let index): row = feed.messages[index]
        case .detached(let index): row = feed.detachedStreaming[index]
        }
        guard row.isStreaming, !row.isFinished, row.content.isEmpty, row.reasoning.isEmpty,
              row.pendingApprovals.isEmpty, row.parts.count <= 1,
              row.parts.allSatisfy({
                  if case .contextAssembly = $0 { return true }
                  return false
              })
        else { return false }
        streamingWriter.cancel(id: id, sessionID: session)
        persist()
        guard phases.isActive(turn), let current = findCurrentMessageUpdate(origin),
              ordinaryWireBinding(sessionID: session, assistantID: id) == nil else { return false }
        row.content = reason
        row.isFinished = true
        row.setStreaming(false)
        switch current {
        case .rendered(let index): feeds[session]?.messages[index] = row
        case .detached(let index): feeds[session]?.detachedStreaming[index] = row
        }
        refreshStreamingSessions()
        return true
    }

    /// - Input: the exact routed writer whose original human/owner became stale.
    /// - Output: a retired in-memory reply only; no persistence or new authority.
    /// - What: cancel that row's pending writer and preserve all previously read text/parts.
    /// - Dependencies: phase and physical feed origin; ordinary ledger rows are excluded.
    @MainActor @discardableResult
    package func retireStaleRoutedAssistantPresentation(for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter) -> Bool {
        guard phases.isActive(turn), let id = turn.assistantID, let session = turn.sessionID,
              let origin = uniqueMessageUpdate(id: id, in: session), origin.role == .assistant, origin.wasStreaming,
              ordinaryWireBinding(sessionID: session, assistantID: id) == nil else { return false }
        if session.utf8.elementsEqual(visibleKey.utf8) { objectWillChange.send() }
        guard phases.isActive(turn), let slot = findCurrentMessageUpdate(origin),
              ordinaryWireBinding(sessionID: session, assistantID: id) == nil,
              let feed = feeds[session] else { return false }
        var row: Message
        switch slot {
        case .rendered(let index): row = feed.messages[index]
        case .detached(let index): row = feed.detachedStreaming[index]
        }
        guard row.isStreaming, !row.isFinished else { return false }
        streamingWriter.cancel(id: id, sessionID: session)
        row.pendingApprovals.removeAll()
        row.finishInterrupted()
        switch slot {
        case .rendered(let index): feeds[session]?.messages[index] = row
        case .detached(let index): feeds[session]?.detachedStreaming[index] = row
        }
        refreshStreamingSessions()
        return true
    }

    /// - Input: the requested message ID and its mutation.
    /// - Output: no result; only the same row in the original chat is updated or queued.
    /// - What: keeps the original publication schedule, but discards offsets invalidated by synchronous observers.
    /// - Dependencies: `publishChange`, `findCurrentMessageUpdate`, `StreamingMessageWriter`.
    package func update(id: String, mutate: (inout Message) -> Void) {
        guard let origin = captureMessageUpdate(id: id) else { return }
        applyUpdate(origin, mutate: mutate)
    }

    /// - Input: message ID, the captured owning session (nil means the unsaved feed), and mutation.
    /// - Output: no result; a missing or ambiguous row is left untouched.
    /// - What: updates only the owning feed, including detached streams, never looking in the selected chat.
    /// - Dependencies: `uniqueMessageUpdate`, `applyUpdate`.
    package func update(id: String, in sessionID: String?, mutate: (inout Message) -> Void) {
        guard let origin = uniqueMessageUpdate(id: id, in: sessionID ?? "") else { return }
        applyUpdate(origin, mutate: mutate)
    }

    /// - Input: the model label and the captured Serve turn.
    /// - Output: whether the owning assistant accepted the app's temporary status.
    /// - What: labels the app's placeholder explicitly instead of guessing where later text originated.
    /// - Dependencies: `applyLiveAssistantUpdate`, `SendStatusText`.
    @MainActor
    @discardableResult
    package func setServeThinkingPlaceholder(modelID: String, for turn: TurnPhaseCenter.Turn,
                                              phases: TurnPhaseCenter) -> Bool {
        guard let id = turn.assistantID else { return false }
        var applied = false
        applyLiveAssistantUpdate(id: id, turn: turn, phases: phases) { row in
            row.setServeThinkingPlaceholder(SendStatusText.thinkingPlaceholder(modelID: modelID))
            applied = true
        }
        return applied
    }

    /// - Input: the Serve HTTP reply, its exact turn, and that turn's optional panel buffer.
    /// - Output: persisted body/parts to synchronize, or nil if the reply lost ownership.
    /// - What: reconciles HTTP and SSE text without letting the app's placeholder become an answer.
    /// - Dependencies: `applyLiveAssistantUpdate`, `MessageResponseMergeLogic`.
    @MainActor
    package func applyServeHTTPResponse(
        _ response: MimoMessageResponse, streamingText: String, waitingForQuestion: Bool,
        for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter
    ) -> (content: String, parts: [MessagePartContent])? {
        guard let id = turn.assistantID else { return nil }
        var receipt: (content: String, parts: [MessagePartContent])?
        applyLiveAssistantUpdate(id: id, turn: turn, phases: phases) { row in
            var existing = row
            // Neither fallback is provider content while this row displays the temporary status.
            if row.isServeThinkingPlaceholder { existing.content = "" }
            let merged = MessageResponseMergeLogic.mergedAssistantMessage(
                existing: existing, serverParts: response.parts, serverText: response.textContent,
                streamingText: row.isServeThinkingPlaceholder ? "" : streamingText
            )
            row.content = merged.content
            row.reasoning = merged.reasoning
            row.parts = MessageResponseMergeLogic.preservingContextAssemblyParts(from: row.parts, into: merged.parts)
            row.isFinished = !waitingForQuestion
            row.setStreaming(waitingForQuestion)
            receipt = (merged.content, merged.parts)
        }
        return phases.isActive(turn) ? receipt : nil
    }

    /// - Input: a valid plain-text delta and the exact turn captured at connection time.
    /// - Output: progress lines when the delta was applied, otherwise nil.
    /// - What: touches only the live assistant row in its owning chat, even during a panel switch.
    /// - Dependencies: `TurnPhaseCenter`, `uniqueMessageUpdate`, `applyUpdate`.
    @MainActor
    package func appendServeTextDelta(_ delta: String, for turn: TurnPhaseCenter.Turn,
                                      phases: TurnPhaseCenter) -> [String]? {
        guard !delta.isEmpty, let id = turn.assistantID else { return nil }
        var progressLines: [String]?
        applyLiveAssistantUpdate(id: id, turn: turn, phases: phases) { message in
            message.content = message.isServeThinkingPlaceholder ? delta : message.content + delta
            progressLines = message.toolProgress.update(text: message.content)
        }
        return progressLines
    }

    /// - Input: a text/reasoning snapshot and its captured reader turn.
    /// - Output: accepted row parts for existing display synchronization, or nil for a stale/unowned row.
    /// - What: replaces only the relevant display part without borrowing a row from the visible chat.
    /// - Dependencies: `applyLiveAssistantUpdate`, `MessageResponseMergeLogic`.
    @MainActor
    package func applyServeTextSnapshot(_ text: String, reasoning: Bool, for turn: TurnPhaseCenter.Turn,
                                        phases: TurnPhaseCenter) -> (parts: [MessagePartContent], progress: [String])? {
        guard !text.isEmpty, let id = turn.assistantID else { return nil }
        var receipt: (parts: [MessagePartContent], progress: [String])?
        applyLiveAssistantUpdate(id: id, turn: turn, phases: phases) { row in
            var progress: [String] = []
            if reasoning {
                row.reasoning = text
                MessageResponseMergeLogic.upsertReasoningPart(&row.parts, text: text)
            } else {
                row.content = text
                progress = row.toolProgress.update(text: text)
                MessageResponseMergeLogic.upsertTextPart(&row.parts, text: text)
            }
            receipt = (row.parts, progress)
        }
        return receipt
    }

    /// - Input: the server's message ID, finish marker, captured turn and its phase owner.
    /// - Output: whether the exact owning assistant row accepted the metadata.
    /// - What: retains the local row key and writes the server alias and final flags together.
    /// - Dependencies: `applyLiveAssistantUpdate`, `SessionSendLogic.assistantUpdateID`.
    @MainActor
    @discardableResult
    package func applyServeMessageMetadata(serverID: String, finished: Bool, for turn: TurnPhaseCenter.Turn,
                                           phases: TurnPhaseCenter) -> Bool {
        guard !serverID.isEmpty, let localID = turn.assistantID, !localID.isEmpty,
              localID != serverID || finished else { return false }
        let hasAlias = localID != serverID
        let rowID = SessionSendLogic.assistantUpdateID(localID: localID, serverID: serverID)
        var applied = false
        applyLiveAssistantUpdate(id: rowID, turn: turn, phases: phases) { row in
            if hasAlias { row.serverID = serverID }
            if finished {
                row.isFinished = true
                row.setStreaming(false)
            }
            applied = true
        }
        return applied
    }

    /// - Input: the exact live turn and its owning assistant row mutation.
    /// - Output: true only when its scoped row accepted the update and the attempt remains live.
    /// - What: lets a routed writer update its reply without closing the whole turn.
    /// - Dependencies: `applyLiveAssistantUpdate`, `TurnPhaseCenter.isActive`.
    @MainActor
    package func updateLiveAssistantReply(
        for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter, fill: (inout Message) -> Void
    ) -> Bool {
        updateLiveAssistantReply(for: turn, phases: phases, recordingLocalPreparation: nil, fill: fill)
    }

    /// - Input: the unchanged scoped assistant update and optional passive observation.
    /// - Output: the existing success receipt.
    /// - What: only the actual post-notification row may receive metadata; no new mutation authority.
    /// - Dependencies: applyLiveAssistantUpdate and exact current feed bytes.
    @MainActor
    package func updateLiveAssistantReply(
        for turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
        recordingLocalPreparation: RecordedLocalPreparationRowWrite?, fill: (inout Message) -> Void
    ) -> Bool {
        guard phases.isActive(turn), let id = turn.assistantID else { return false }
        var applied = false
        applyLiveAssistantUpdate(id: id, turn: turn, phases: phases,
                                 recordingLocalPreparation: recordingLocalPreparation) { row in
            fill(&row)
            applied = true
        }
        return applied && phases.isActive(turn)
    }

    /// - Input: the exact turn, its phase owner, a finalization action, and the reply fields.
    /// - Output: true only if its row accepted the reply and its finalization receipt is still current.
    /// - What: presents the terminal row before emitting phase completion; never updates the selected chat by ID alone.
    /// - Dependencies: `updateLiveAssistantReply`, `TurnPhaseCenter.isActive`.
    @MainActor
    package func deliverTerminalAssistantReply(
        for turn: TurnPhaseCenter.Turn,
        phases: TurnPhaseCenter,
        ordinaryTerminal: OrdinaryWireHistory.TurnState? = nil,
        finish: (TurnPhaseCenter.Turn) -> Bool,
        fill: (inout Message) -> Void
    ) -> Bool {
        let terminalState = ordinaryTerminalLedgerState(for: turn)
        // The once-claimed model outcome owns terminal presentation only
        // after the exact ledger checkpoint succeeded.
        if phases.isOrdinaryTerminalReserved(turn) {
            guard let ordinaryTerminal, ordinaryTerminal == terminalState,
                  phases.committedOrdinaryTerminalState(for: turn) == ordinaryTerminal else { return false }
        } else if ordinaryTerminal != nil { return false }
        let applied = updateLiveAssistantReply(for: turn, phases: phases) { row in
            fill(&row)
            if terminalState == .interrupted { row.finishInterrupted() }
            else {
                row.isFinished = true
                row.setStreaming(false)
            }
        }
        guard phases.isActive(turn) else { return false }
        let ordinarySaved = ordinaryTerminalPresentationSaved(turn)
        if let ordinaryTerminal {
            // Armed only now, after the actual body write and any synchronous
            // observer notifications. No generic phase event can consume the
            // terminal outcome during the preceding storage suspension.
            guard phases.admitOrdinaryTerminalPresentation(ordinaryTerminal, for: turn) else { return false }
        }
        let closed = finish(turn)
        return applied && ordinarySaved && closed && phases.turn(for: turn.sessionID) == turn && !phases.isActive(turn)
    }

    /// - Input: the destination row ID, its originating turn, phase owner, and mutation.
    /// - Output: no result; an absent, ambiguous, stale or non-assistant row is not written.
    /// - What: requires the identical turn both before and after synchronous publication.
    /// - Dependencies: `uniqueMessageUpdate`, `applyUpdate`, `TurnPhaseCenter.isActive`.
    @MainActor
    private func applyLiveAssistantUpdate(id: String, turn: TurnPhaseCenter.Turn, phases: TurnPhaseCenter,
                                      recordingLocalPreparation: RecordedLocalPreparationRowWrite? = nil,
                                      mutate: (inout Message) -> Void) {
        guard phases.isActive(turn),
              let origin = uniqueMessageUpdate(id: id, in: turn.sessionID ?? ""),
              origin.role == .assistant else { return }
        applyUpdate(origin, stillAllowed: { phases.isActive(turn) },
                    recordingLocalPreparation: recordingLocalPreparation, wireOrigin: turn, mutate: mutate)
    }

    /// - Input: captured row identity, time-sensitive permit, and mutation.
    /// - Output: no result; publishes and saves at the same cadence as an ordinary update.
    /// - What: preserves the owning row even if notification subscribers change the visible chat.
    /// - Dependencies: `findCurrentMessageUpdate`, `StreamingMessageWriter`.
    private func applyUpdate(_ origin: MessageUpdateOrigin, stillAllowed: () -> Bool = { true },
                             recordingLocalPreparation: RecordedLocalPreparationRowWrite? = nil,
                             wireOrigin: TurnPhaseCenter.Turn? = nil,
                             mutate: (inout Message) -> Void) {
        let ordinaryBinding = ordinaryWireBinding(sessionID: origin.sessionID, assistantID: origin.id)
        guard ordinaryBinding == nil || ordinaryBinding?.turn == wireOrigin else { return }
        let notifiedSynchronously: Bool
        if origin.sessionID != visibleKey {
            notifiedSynchronously = false
        } else if origin.slot.isDetached {
            objectWillChange.send()
            notifiedSynchronously = true
        } else {
            notifiedSynchronously = publishChange(coalescing: origin.wasStreaming)
        }

        // A synchronous subscriber can move, remove or replace the row.
        // Background and coalesced/deferred updates keep the indexed path.
        guard let slot = notifiedSynchronously ? findCurrentMessageUpdate(origin) : origin.slot,
              stillAllowed(), ordinaryBindingIsCurrent(ordinaryBinding, sessionID: origin.sessionID,
                                                       assistantID: origin.id) else { return }
        let updated: Message
        let key = origin.sessionID
        // Check the real key before the inout mutation. A dictionary write
        // itself may preserve or replace a canonically equivalent spelling.
        let exactPreparationFeed = recordingLocalPreparation != nil
            && feeds.keys.contains { $0.utf8.elementsEqual(key.utf8) }
        switch slot {
        case .rendered(let index):
            mutate(&feeds[key]!.messages[index])
            if let recordingLocalPreparation, exactPreparationFeed {
                let actualKey = feeds.keys.first { $0 == key }
                recordingLocalPreparation.record(into: &feeds[key]!.messages[index],
                    sessionID: key, actualFeedKey: actualKey, allowingNewFeed: false)
            }
            updated = feeds[key]!.messages[index]
        case .detached(let index):
            mutate(&feeds[key]!.detachedStreaming[index])
            if let recordingLocalPreparation, exactPreparationFeed {
                let actualKey = feeds.keys.first { $0 == key }
                recordingLocalPreparation.record(into: &feeds[key]!.detachedStreaming[index],
                    sessionID: key, actualFeedKey: actualKey, allowingNewFeed: false)
            }
            updated = feeds[key]!.detachedStreaming[index]
        }
        if !key.isEmpty {
            streamingWriter.note(updated, sessionID: key, scopedWrite: ordinaryBinding.map(scopedOrdinaryWireWrite))
        }
        if origin.slot.isDetached || slot.isDetached || origin.wasStreaming != updated.isStreaming {
            refreshStreamingSessions()
        }
    }

    /// - Input: message ID before publishing any changes.
    /// - Output: the existing row's chat, lane, and immutable identity, if present.
    /// - What: uses the existing visible/background search before trying the detached streams.
    /// - Dependencies: `locateFeedMessage`, `feeds`.
    private func captureMessageUpdate(id: String) -> MessageUpdateOrigin? {
        if let (key, index) = locateFeedMessage(id: id), let message = feeds[key]?.messages[index] {
            return MessageUpdateOrigin(sessionID: key, slot: .rendered(index), message: message)
        }
        for (key, feed) in feeds {
            if let index = feed.detachedStreaming.firstIndex(where: { $0.id == id }) {
                return MessageUpdateOrigin(sessionID: key, slot: .detached(index), message: feed.detachedStreaming[index])
            }
        }
        return nil
    }

    /// - Input: the row identity from before notification.
    /// - Output: a unique matching slot in its original chat, even after a lane move.
    /// - What: reads only the captured chat and rejects ambiguous matches.
    ///   This is logical identity, not an incarnation token: recreation with the identical tuple is indistinguishable.
    /// - Dependencies: `feeds`, `MessageUpdateOrigin`.
    private func findCurrentMessageUpdate(_ origin: MessageUpdateOrigin) -> MessageUpdateSlot? {
        guard let current = uniqueMessageUpdate(id: origin.id, in: origin.sessionID),
              current.timestamp == origin.timestamp, current.role == origin.role else { return nil }
        return current.slot
    }

    /// - Input: a message ID and the exact feed key.
    /// - Output: the uniquely matching row, including its lane and logical identity.
    /// - What: rejects even a duplicate spread across the rendered and detached lanes.
    /// - Dependencies: `feeds`, `MessageUpdateOrigin`.
    private func uniqueMessageUpdate(id: String, in sessionID: String) -> MessageUpdateOrigin? {
        guard feeds.keys.contains(where: { $0.utf8.elementsEqual(sessionID.utf8) }),
              let feed = feeds[sessionID] else { return nil }
        var match: MessageUpdateOrigin?
        for (index, message) in feed.messages.enumerated() where message.id.utf8.elementsEqual(id.utf8) {
            guard match == nil else { return nil }
            match = MessageUpdateOrigin(sessionID: sessionID, slot: .rendered(index), message: message)
        }
        for (index, message) in feed.detachedStreaming.enumerated() where message.id.utf8.elementsEqual(id.utf8) {
            guard match == nil else { return nil }
            match = MessageUpdateOrigin(sessionID: sessionID, slot: .detached(index), message: message)
        }
        return match
    }
}
