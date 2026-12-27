import Foundation
import Combine

import MyCoderCore
import MyCoderStorage

/// Notification for a completed local index-only publication, not a change
/// to canonical message data or permission to operate on any history row.
package struct OpeningNavigatorMetadataPublication: Equatable, Sendable {
    package let id: UUID
    let sessionID: Data
    let visitID: UUID
    let mutationID: UUID
    let canonicalEpoch: OpeningNavigatorCanonicalEpoch
}

/// Unknown history bridges keep the original generic publication. The local
/// database opts in only through its existing prepared read-epoch machinery.
protocol OpeningNavigatorMetadataEpochReading: MessageHistoryBridging {
    /// - Input: bound local bridge.
    /// - Output: prepared scalar read epoch or nil.
    /// - What: never infer metadata-only publication from an unknown store.
    /// - Dependencies: existing local storage epoch.
    func openingNavigatorMetadataEpoch() -> LocalHistoryNavigatorMetadataEpoch?
}

extension DatabaseBridge: OpeningNavigatorMetadataEpochReading {
    /// - Input: this actual bridge's database.
    /// - Output: current scalar read epoch, if known.
    /// - What: no history payload or content mutation.
    /// - Dependencies: DatabaseManager.navigatorMetadataReadEpoch.
    func openingNavigatorMetadataEpoch() -> LocalHistoryNavigatorMetadataEpoch? {
        db.navigatorMetadataReadEpoch()
    }
}

struct OpeningNavigatorCanonicalEpoch: Equatable, Sendable {
    let bridge: ObjectIdentifier
    let storage: LocalHistoryNavigatorMetadataEpoch
}

/// The navigator is a separate projection. Publishing it never replaces
/// the visible message rows or changes the main chat's scroll anchor.
extension MessageStore {
    enum NavigatorPresentation: Equatable {
        case legacy, pendingLocal, complete
    }

    /// A projection completion alone must not invalidate a chat reading anchor.
    package var openingNavigatorMetadataChanges: AnyPublisher<OpeningNavigatorMetadataPublication, Never> {
        openingNavigatorMetadataSubject.eraseToAnyPublisher()
    }

    /// - Input: immutable publication received by the local panel.
    /// - Output: true only for the still-current completed local metadata visit.
    /// - What: a reentrant subscriber or A→B→A cannot revive an old UI pulse.
    /// - Dependencies: exact chat bytes, visit, metadata revision and owning task.
    package func isCurrentOpeningNavigatorMetadata(_ publication: OpeningNavigatorMetadataPublication) -> Bool {
        ownsOpeningNavigatorMetadata(publication)
            && captureOpeningNavigatorCanonicalEpoch() == publication.canonicalEpoch
    }

    /// - Input: previously published metadata identity.
    /// - Output: whether its original exact visit still owns the delivery.
    /// - What: distinguish an old epoch from a reentrant successor before invalidating anything.
    /// - Dependencies: original task cleanup, exact owner and current publication.
    private func ownsOpeningNavigatorMetadata(_ publication: OpeningNavigatorMetadataPublication) -> Bool {
        guard let sessionID = currentSessionID,
              Data(sessionID.utf8) == publication.sessionID,
              hasExactOpeningNavigatorFeed(sessionID: sessionID) else { return false }
        return publishedOpeningNavigatorMetadata == publication
            && ObjectIdentifier(dbBridge) == publication.canonicalEpoch.bridge
            && partsHydrationVisitID == publication.visitID
            && openingNavigatorMutationID == publication.mutationID
            && openingNavigatorReadID == nil && openingNavigatorRead == nil
            && feeds[sessionID]?.navigatorPresentation == .complete
    }

    /// - Input: actual local bridge before the ordinary tail read begins.
    /// - Output: bounded connection/write identity, or nil for unknown storage.
    /// - What: external or same-connection changes never become metadata-only authority.
    /// - Dependencies: exact bridge and existing SQLite read epoch.
    func captureOpeningNavigatorCanonicalEpoch() -> OpeningNavigatorCanonicalEpoch? {
        guard let bridge = dbBridge as? any OpeningNavigatorMetadataEpochReading,
              let storage = bridge.openingNavigatorMetadataEpoch() else { return nil }
        return .init(bridge: ObjectIdentifier(bridge), storage: storage)
    }

    /// - Input: current bridge. - Output: canonical storage version, if available.
    /// - What: recheck a cold tail immediately before its first presentation.
    /// - Dependencies: the same local epoch reader as the deferred navigator.
    package var passiveOpeningStorageEpoch: LocalHistoryNavigatorMetadataEpoch? {
        captureOpeningNavigatorCanonicalEpoch()?.storage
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
        let pending = openingNavigatorRead
        openingNavigatorRead = nil
        openingNavigatorReadID = nil
        publishedOpeningNavigatorMetadata = nil
        pending?.cancel()
    }

    /// - Input: a local user append or a confirmed deletion.
    /// - Output: none.
    /// - What: fences any index already captured by the in-flight read.
    /// - Dependencies: openingNavigatorRead.
    func invalidateOpeningNavigatorSnapshot() {
        publishedOpeningNavigatorMetadata = nil
        if openingNavigatorRead != nil { openingNavigatorMutationID = UUID() }
    }

    /// - Input: session already displaying its local rows.
    /// - Output: schedules a read scoped to that visit.
    /// - What: reads the index and offset off the UI actor. If a mutation
    ///   invalidates the result, retry against the newest version without
    ///   starting a second concurrent read for the same visit.
    /// - Dependencies: MessageHistoryBridging, partsHydrationVisitID.
    func loadOpeningNavigatorInBackground(sessionID: String, canonicalEpoch: OpeningNavigatorCanonicalEpoch? = nil) {
        cancelOpeningNavigatorRead()
        let visit = partsHydrationVisitID
        let bridge = dbBridge
        let readID = UUID()
        openingNavigatorReadID = readID
        #if DEBUG
        let readGate = openingNavigatorReadGate
        #endif
        openingNavigatorRead = Task { @MainActor [weak self] in
            defer { self?.finishOpeningNavigatorRead(id: readID) }
            #if DEBUG
            if let readGate { await readGate() }
            #endif
            while !Task.isCancelled {
                guard let request = self?.openingNavigatorRequest(sessionID: sessionID, visit: visit, readID: readID) else { return }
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
                if self.applyOpeningNavigator(result, sessionID: sessionID, visit: visit, readID: readID,
                                              request: request, canonicalEpoch: canonicalEpoch) { return }
            }
        }
    }

    /// - Input: exact task identity reaching success, cancellation or teardown.
    /// - Output: only that task's reference is cleared.
    /// - What: metadata subscribers may synchronously start a successor; old cleanup cannot clear it.
    /// - Dependencies: owner-local read identity.
    private func finishOpeningNavigatorRead(id: UUID) {
        guard openingNavigatorReadID == id else { return }
        openingNavigatorReadID = nil
        openingNavigatorRead = nil
    }

    /// - Input: session and visit.
    /// - Output: current boundary and mutation identity if still applicable.
    /// - What: takes a fresh projection receipt before each read.
    /// - Dependencies: SessionFeed.
    private func openingNavigatorRequest(sessionID: String, visit: UUID, readID: UUID) -> OpeningNavigatorRequest? {
        guard openingNavigatorReadID == readID,
              currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true, partsHydrationVisitID == visit,
              hasExactOpeningNavigatorFeed(sessionID: sessionID),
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
        _ result: OpeningNavigatorProjection, sessionID: String, visit: UUID, readID: UUID,
        request: OpeningNavigatorRequest, canonicalEpoch: OpeningNavigatorCanonicalEpoch?
    ) -> Bool {
        guard ownsOpeningNavigator(sessionID: sessionID, visit: visit, readID: readID, request: request) else { return false }
        // Only a known local unchanged write epoch can bypass the old broad
        // source notification. Unknown, reopened or written storage keeps it.
        let metadataEpoch: OpeningNavigatorCanonicalEpoch? = canonicalEpoch.flatMap { epoch in
            guard let current = captureOpeningNavigatorCanonicalEpoch(), epoch == current else { return nil }
            return epoch
        }
        if metadataEpoch == nil { objectWillChange.send() }
        guard ownsOpeningNavigator(sessionID: sessionID, visit: visit, readID: readID, request: request),
              var feed = feeds[sessionID] else { return false }

        feed.navigatorIndex = UserMessageIndexLogic.merging(messages: feed.messages, into: result.entries)
        feed.navigatorPresentation = .complete
        if feed.windowStart == request.start,
           feed.messages.first.map({ Data($0.id.utf8) }) == request.firstID.map({ Data($0.utf8) }) {
            feed.olderUserMessageCount = result.olderUsers
        }
        feeds[sessionID] = feed
        if let metadataEpoch {
            finishOpeningNavigatorRead(id: readID)
            let publication = OpeningNavigatorMetadataPublication(id: UUID(), sessionID: Data(sessionID.utf8),
                visitID: visit, mutationID: request.mutationID, canonicalEpoch: metadataEpoch)
            publishedOpeningNavigatorMetadata = publication
            openingNavigatorMetadataSubject.send(publication)
            // Subscribers execute synchronously. A recipient can perform a
            // real write/reopen or change visits during delivery. Revoke an
            // observed changed epoch broadly, but never the successor visit.
            if ownsOpeningNavigatorMetadata(publication),
               captureOpeningNavigatorCanonicalEpoch() != publication.canonicalEpoch {
                publishedOpeningNavigatorMetadata = nil
                objectWillChange.send()
            }
        }
        return true
    }

    /// - Input: actual async delivery and its original exact request.
    /// - Output: current task, feed key and visit still belong to the same chat.
    /// - What: reentrant generic publication, stale result or unicode alias cannot apply metadata.
    /// - Dependencies: local task, exact byte identity and mutation receipt.
    private func ownsOpeningNavigator(sessionID: String, visit: UUID, readID: UUID,
                                      request: OpeningNavigatorRequest) -> Bool {
        !Task.isCancelled && openingNavigatorReadID == readID
            && currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true
            && partsHydrationVisitID == visit && openingNavigatorMutationID == request.mutationID
            && hasExactOpeningNavigatorFeed(sessionID: sessionID)
    }

    /// - Input: exact persisted chat ID.
    /// - Output: byte-identical stored feed key.
    /// - What: reject normalized dictionary aliases without a linear scan.
    /// - Dependencies: Dictionary.index(forKey:) and UTF-8 bytes.
    private func hasExactOpeningNavigatorFeed(sessionID: String) -> Bool {
        guard let index = feeds.index(forKey: sessionID) else { return false }
        return feeds[index].key.utf8.elementsEqual(sessionID.utf8)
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
