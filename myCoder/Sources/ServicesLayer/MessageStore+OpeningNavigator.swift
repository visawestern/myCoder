import Foundation

import MyCoderCore

/// The navigator is a separate projection. Publishing it never replaces
/// the visible message rows or changes the main chat's scroll anchor.
extension MessageStore {
    enum NavigatorPresentation: Equatable {
        case legacy, pendingLocal, complete
    }

    /// A cold local tail does not know its session-wide ordinals yet.
    package var presentedNavigatorIndex: [UserMessageIndexEntry] {
        guard let feed = feeds[visibleKey], feed.navigatorPresentation != .pendingLocal else { return [] }
        return feed.navigatorIndex
    }

    /// - Input: unloaded local message id.
    /// - Output: whether deletion was confirmed by the database.
    /// - What: fences the projection. If the row was before the visible
    ///   window in this chat, moves only the numeric boundary.
    /// - Dependencies: MessageHistoryBridging, local rank lookup.
    func removeUnloadedHistoryRowFencingNavigator(id: String) -> Bool {
        let bridge = dbBridge
        let reader = bridge as? any LocalHistoryMessagePositionReading
        let boundary = reader.flatMap { unloadedDeletionBoundary(id: id, reader: $0) }
        guard bridge.deleteMessage(id: id) else { return false }
        invalidateOpeningNavigatorSnapshot()
        if let boundary, let reader {
            updateBoundaryAfterUnloadedDeletion(boundary, deletedID: id, reader: reader)
        }
        return true
    }

    /// - Input: target and the local store that will perform the deletion.
    /// - Output: a visit's existing window boundary if the row precedes it.
    /// - What: verifies both ranks in the same chat before touching cache metadata.
    /// - Dependencies: localMessagePosition, partsHydrationVisitID.
    private func unloadedDeletionBoundary(
        id: String, reader: any LocalHistoryMessagePositionReading
    ) -> UnloadedDeletionBoundary? {
        guard let sessionID = currentSessionID, let feed = feeds[sessionID],
              let previousStart = feed.windowStart, let firstID = feed.messages.first?.id,
              let deleted = reader.localMessagePosition(sessionID: sessionID, messageID: id),
              let first = reader.localMessagePosition(sessionID: sessionID, messageID: firstID),
              deleted < first else { return nil }
        return UnloadedDeletionBoundary(sessionID: sessionID, visit: partsHydrationVisitID,
                                        firstID: firstID, previousStart: previousStart)
    }

    /// - Input: confirmed deletion and the prior boundary for its own visit.
    /// - Output: updates only index metadata, not rows, geometry or scroll intent.
    /// - What: reads the actual rank after deletion and rejects a superseded window.
    /// - Dependencies: localMessagePosition, userMessageCountBefore.
    private func updateBoundaryAfterUnloadedDeletion(
        _ boundary: UnloadedDeletionBoundary, deletedID: String, reader: any LocalHistoryMessagePositionReading
    ) {
        let sessionID = boundary.sessionID
        guard currentSessionID == sessionID, partsHydrationVisitID == boundary.visit,
              let start = reader.localMessagePosition(sessionID: sessionID, messageID: boundary.firstID) else {
            return
        }
        let olderUsers = reader.userMessageCountBefore(sessionId: sessionID, index: start)
        objectWillChange.send()
        guard currentSessionID == sessionID, partsHydrationVisitID == boundary.visit,
              var feed = feeds[sessionID], feed.messages.first?.id == boundary.firstID,
              feed.windowStart == boundary.previousStart else { return }
        feed.windowStart = start
        feed.hasMoreMessages = start > 0
        feed.olderUserMessageCount = olderUsers
        feed.navigatorIndex = UserMessageIndexLogic.removing(id: deletedID, from: feed.navigatorIndex)
        feeds[sessionID] = feed
    }

    /// - Input: none.
    /// - Output: invalidates the deferred read for the previous opening.
    /// - What: both session changes and same-session reloads cancel the task.
    /// - Dependencies: Task.
    func cancelOpeningNavigatorRead() {
        openingNavigatorRead?.cancel()
        openingNavigatorRead = nil
    }

    /// - Input: a local user append or a confirmed deletion.
    /// - Output: none.
    /// - What: fences any index already captured by the in-flight read.
    /// - Dependencies: openingNavigatorRead.
    func invalidateOpeningNavigatorSnapshot() {
        if openingNavigatorRead != nil { openingNavigatorMutationID = UUID() }
    }

    /// - Input: session already displaying its local rows.
    /// - Output: schedules a read scoped to that visit.
    /// - What: reads the index and offset off the UI actor. If a mutation
    ///   invalidates the result, retry against the newest version without
    ///   starting a second concurrent read for the same visit.
    /// - Dependencies: MessageHistoryBridging, partsHydrationVisitID.
    func loadOpeningNavigatorInBackground(sessionID: String) {
        let visit = partsHydrationVisitID
        let bridge = dbBridge
        openingNavigatorRead = Task { @MainActor [weak self] in
            defer { if !Task.isCancelled { self?.openingNavigatorRead = nil } }
            while !Task.isCancelled {
                guard let request = self?.openingNavigatorRequest(sessionID: sessionID, visit: visit) else { return }
                let read = Task.detached(priority: .utility) { () -> OpeningNavigatorProjection? in
                    guard !Task.isCancelled else { return nil }
                    let entries = bridge.loadNavigatorIndex(sessionId: sessionID)
                    guard !Task.isCancelled else { return nil }
                    return OpeningNavigatorProjection(
                        entries: entries,
                        olderUsers: bridge.userMessageCountBefore(sessionId: sessionID, index: request.start)
                    )
                }
                let result = await withTaskCancellationHandler {
                    await read.value
                } onCancel: {
                    read.cancel()
                }
                guard let self, !Task.isCancelled, let result else { return }
                if self.applyOpeningNavigator(result, sessionID: sessionID, visit: visit, request: request) { return }
            }
        }
    }

    /// - Input: session and visit.
    /// - Output: current boundary and mutation identity if still applicable.
    /// - What: takes a fresh projection receipt before each read.
    /// - Dependencies: SessionFeed.
    private func openingNavigatorRequest(sessionID: String, visit: UUID) -> OpeningNavigatorRequest? {
        guard currentSessionID == sessionID, partsHydrationVisitID == visit,
              let feed = feeds[sessionID], let start = feed.windowStart else { return nil }
        return OpeningNavigatorRequest(mutationID: openingNavigatorMutationID,
                                       start: start, firstID: feed.messages.first?.id)
    }

    /// - Input: projection and its owning visit, mutation and boundary.
    /// - Output: whether the current version was applied.
    /// - What: rejects stale mutations (including old ids not in the tail).
    ///   A moved page keeps its own user offset.
    /// - Dependencies: UserMessageIndexLogic, openingNavigatorMutationID.
    private func applyOpeningNavigator(
        _ result: OpeningNavigatorProjection, sessionID: String, visit: UUID, request: OpeningNavigatorRequest
    ) -> Bool {
        guard currentSessionID == sessionID, partsHydrationVisitID == visit,
              openingNavigatorMutationID == request.mutationID, feeds[sessionID] != nil else { return false }
        objectWillChange.send()
        guard !Task.isCancelled, currentSessionID == sessionID, partsHydrationVisitID == visit,
              openingNavigatorMutationID == request.mutationID, var feed = feeds[sessionID] else { return false }

        feed.navigatorIndex = UserMessageIndexLogic.merging(messages: feed.messages, into: result.entries)
        feed.navigatorPresentation = .complete
        if feed.windowStart == request.start, feed.messages.first?.id == request.firstID {
            feed.olderUserMessageCount = result.olderUsers
        }
        feeds[sessionID] = feed
        return true
    }
}

private struct UnloadedDeletionBoundary {
    let sessionID: String
    let visit: UUID
    let firstID: String
    let previousStart: Int
}

private struct OpeningNavigatorRequest: Sendable {
    let mutationID: UUID
    let start: Int
    let firstID: String?
}

private struct OpeningNavigatorProjection: Sendable {
    let entries: [UserMessageIndexEntry]
    let olderUsers: Int
}
