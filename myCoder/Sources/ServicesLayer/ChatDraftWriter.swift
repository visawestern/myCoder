import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage

/// Writes each distinct text-and-attachments snapshot in submission order.
/// Only SQLite success advances the deduplication cache. An uncommitted
/// snapshot stays available to the composer during this process's lifetime.
package final class ChatDraftWriter: Sendable {

    package struct Snapshot: Equatable, Sendable {
        package let text: String?
        package let attachmentsJSON: String?
        fileprivate let manualGuideReadWitness: ManualGuideChatPreviewReceipt?

        package init(text: String? = nil, attachmentsJSON: String? = nil) {
            self.init(text: text, attachmentsJSON: attachmentsJSON, witness: nil)
        }

        private init(text: String?, attachmentsJSON: String?, witness: ManualGuideChatPreviewReceipt?) {
            self.text = text
            self.attachmentsJSON = attachmentsJSON
            manualGuideReadWitness = witness
        }

        /// - Input: an optional exact persisted owner of this read.
        /// - Output: byte-identical draft content with a hydration witness.
        /// - What: retain ownership through detached load and restoration.
        /// - Dependencies: ManualGuideChatPreviewReceipt.
        fileprivate func withManualGuideReadWitness(_ witness: ManualGuideChatPreviewReceipt?) -> Self {
            .init(text: text, attachmentsJSON: attachmentsJSON, witness: witness)
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            // The read witness fences a later hydration; it is not draft content.
            sameBytes(lhs.text, rhs.text) && sameBytes(lhs.attachmentsJSON, rhs.attachmentsJSON)
        }

        /// - Input: two optional serialized draft fields.
        /// - Output: true only for matching exact UTF-8 or both nil.
        /// - What: never turn a byte-distinct Unicode edit into a duplicate.
        /// - Dependencies: optional values and UTF-8 byte comparison.
        private static func sameBytes(_ lhs: String?, _ rhs: String?) -> Bool {
            switch (lhs, rhs) {
            case (nil, nil): return true
            case let (lhs?, rhs?): return lhs.utf8.elementsEqual(rhs.utf8)
            default: return false
            }
        }
    }

    package typealias StatusChange = @MainActor @Sendable () -> Void

    private struct Pending: Sendable {
        let snapshot: Snapshot
        var inFlight: Bool
        let manualGuideOwner: ManualGuideChatPreviewReceipt?
    }

    private struct SessionState: Sendable {
        var revision: UInt64 = 0
        var saved: Snapshot?
        var savedManualGuideOwner: ManualGuideChatPreviewReceipt?
        var pending: Pending?
        // A rejected API edit must not replace a failed local edit awaiting retry.
        var failedComposerEdit: Pending?
        var failed = false
        // A conditional post-commit replacement has no unscoped retry or
        // pending empty snapshot. A real later edit must not be deduplicated
        // against the soon-to-be-replaced old saved draft.
        var committedComposerDraftTicket: UUID?
    }

    private enum PersistenceFailure: Error {
        case sessionMissing
        case manualGuideOwnerChanged
        case manualGuideWritePending
        case databaseError(String)
    }

    private let queue: DispatchQueue
    // An injected manager is captured once, not evaluated on a later GCD work item.
    // The default remains lazy so constructing unused process services does not open SQLite.
    private let explicitDatabase: DatabaseManager?
    private var database: DatabaseManager { explicitDatabase ?? .shared }
    private let sessions = Mutex<[Data: SessionState]>([:])

    /// - Input: the owning database and a serial writer queue.
    /// - Output: independent write state for that database.
    /// - What: SQLite calls run only on the writer queue; the mutex protects only draft state.
    /// - Dependencies: `DatabaseManager`, `DispatchQueue`.
    package init(database: DatabaseManager? = nil,
                 queue: DispatchQueue = DispatchQueue(label: "com.mycoder.chat-draft-writer", qos: .utility)) {
        explicitDatabase = database
        self.queue = queue
    }

    /// - Input: the expected injected database manager instance.
    /// - Output: true only for exactly that explicit manager.
    /// - What: identity check without resolving the process default or touching SQLite.
    /// - Dependencies: immutable explicitDatabase.
    package func hasExplicitDatabaseOwner(_ expected: DatabaseManager) -> Bool {
        explicitDatabase === expected
    }

    /// - Input: chat, raw composer input, and an optional failure status observer.
    /// - Output: none; enqueue a normalized snapshot.
    /// - What: retries an identical submission if the previous write failed.
    /// - Dependencies: `makeSnapshot`, `save(sessionID:snapshot:onStatusChange:)`.
    package func save(sessionID: String, text: String, images: [ClipboardImage], files: [FileInfo],
                      onStatusChange: StatusChange? = nil) {
        save(sessionID: sessionID, snapshot: Self.makeSnapshot(text: text, images: images, files: files),
             onStatusChange: onStatusChange)
    }

    /// - Input: chat, an immutable snapshot, and an optional failure status observer.
    /// - Output: none; queue a changed or explicitly resubmitted failed write.
    /// - What: admission and queue submission share the lock, so concurrent callers cannot invert writes.
    /// - Dependencies: `enqueue`, `sessions`.
    package func save(sessionID: String, snapshot: Snapshot, onStatusChange: StatusChange? = nil) {
        sessions.withLock { state in
            let current = state[Data(sessionID.utf8)] ?? SessionState()
            if current.committedComposerDraftTicket != nil,
               current.pending?.manualGuideOwner == nil {
                enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: onStatusChange, state: &state)
                return
            }
            if let pending = current.pending {
                if pending.snapshot == snapshot {
                    if pending.inFlight {
                        // The original protected write is still queued before
                        // the conditional cleanup. Retire cleanup on a later
                        // matching save without replacing its manual-guide
                        // receipt or reissuing that write without ownership.
                        if current.committedComposerDraftTicket != nil {
                            var retained = current
                            retained.committedComposerDraftTicket = nil
                            state[Data(sessionID.utf8)] = retained
                        }
                        return
                    }
                    // A duplicate SwiftUI change or retry cannot downgrade the
                    // still-pending manual Add to an unscoped session-ID write.
                    enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: onStatusChange,
                            state: &state, manualGuideOwner: pending.manualGuideOwner)
                    return
                }
            } else if current.saved == snapshot {
                return
            }
            enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: onStatusChange, state: &state)
        }
    }

    /// - Input: explicitly admitted Add snapshot, original physical receipt and observer.
    /// - Output: true when the owned write is queued; false for obsolete ownership.
    /// - What: retain the exact receipt through queueing; never downgrade to session-ID-only.
    /// - Dependencies: explicit database, manualGuideCurrent and enqueue.
    @discardableResult
    package func saveManualGuide(sessionID: String, snapshot: Snapshot,
                                 owner: ManualGuideChatPreviewReceipt, onStatusChange: StatusChange? = nil) -> Bool {
        guard explicitDatabase != nil, owner.matchesSessionID(sessionID),
              manualGuideCurrent(owner) else { return false }
        sessions.withLock { state in
            enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: onStatusChange,
                    state: &state, manualGuideOwner: owner)
        }
        return true
    }

    /// - Input: chat and optional failure status observer.
    /// - Output: none; enqueue clearing both values.
    /// - What: orders clearing with saves and remembers it as pending until committed.
    /// - Dependencies: `save(sessionID:snapshot:onStatusChange:)`.
    package func clear(sessionID: String, onStatusChange: StatusChange? = nil) {
        let empty = Snapshot()
        sessions.withLock { state in
            if let pending = state[Data(sessionID.utf8)]?.pending, pending.inFlight, pending.snapshot == empty { return }
            enqueue(sessionID: sessionID, snapshot: empty, onStatusChange: onStatusChange, state: &state)
        }
    }

    /// - Input: one committed composer request's physical session, admitted draft and replacement.
    /// - Output: none; the serial writer privately admits one conditional update.
    /// - What: never queue an unscoped empty snapshot or retry it by ID. A later local
    ///   edit supersedes the ticket; foreign/newer persisted data is never cleared.
    /// - Dependencies: exact injected database, immutable owner, queue and revisions.
    package func replaceCommittedComposerDraft(sessionID: String, owner: ComposerLaunchStorageWitness,
        expected: [Snapshot], replacement: Snapshot) {
        guard explicitDatabase != nil, (1...2).contains(expected.count) else { return }
        let previous = expected.map { ComposerLaunchDraftFields(text: $0.text, attachmentsJSON: $0.attachmentsJSON) }
        let next = ComposerLaunchDraftFields(text: replacement.text, attachmentsJSON: replacement.attachmentsJSON)
        let key = Data(sessionID.utf8)
        let ticket = UUID()
        sessions.withLock { state in
            var current = state[key] ?? SessionState()
            let revision = current.revision
            current.committedComposerDraftTicket = ticket
            state[key] = current
            queue.async {
                self.persistCommittedComposerDraft(sessionID: sessionID, key: key, ticket: ticket, revision: revision,
                    owner: owner, expected: previous, replacement: next)
            }
        }
    }

    /// - Input: owned queued replacement and its exact local revision.
    /// - Output: no generic pending/failed write; the database performs the actual CAS.
    /// - What: leave the original/newer draft intact if ownership or bytes cannot be proved.
    /// - Dependencies: writer ticket, SQLite transaction and invalidation of old dedup state.
    private func persistCommittedComposerDraft(sessionID: String, key: Data, ticket: UUID, revision: UInt64,
        owner: ComposerLaunchStorageWitness, expected: [ComposerLaunchDraftFields],
        replacement: ComposerLaunchDraftFields) {
        let admitted = sessions.withLock { state in
            state[key]?.committedComposerDraftTicket == ticket && state[key]?.revision == revision
        }
        if admitted {
            do {
                _ = try database.replaceCommittedComposerDraft(sessionID: sessionID, owner: owner,
                    expected: expected, replacement: replacement)
            } catch {
                // The committed human is not retried. Retain the database
                // draft when a conditional write fails rather than widening scope.
                AppLog.reportFailure("Replace committed composer draft", error: Self.safeDatabaseFailure(error))
            }
        }
        sessions.withLock { state in
            guard var current = state[key], current.committedComposerDraftTicket == ticket else { return }
            current.committedComposerDraftTicket = nil
            if current.revision == revision {
                // No empty pending value, no detached ownerless replacement.
                // A later load rereads SQLite; a later edit cannot dedup
                // against pre-clear bytes even after a safe no-op.
                current.saved = nil
                current.savedManualGuideOwner = nil
                if current.pending == nil { current.revision &+= 1 }
            }
            state[key] = current
        }
    }

    /// - Input: chat and optional failure status observer.
    /// - Output: none; queue a local retry only of that chat's current failed snapshot.
    /// - What: ignores in-flight or replaced results; never resends a message or calls a provider.
    /// - Dependencies: `sessions`, `enqueue`.
    package func retryFailedWrite(sessionID: String, onStatusChange: StatusChange? = nil) {
        sessions.withLock { state in
            guard let current = state[Data(sessionID.utf8)], current.failed,
                  let pending = current.pending, !pending.inFlight else { return }
            enqueue(sessionID: sessionID, snapshot: pending.snapshot, onStatusChange: onStatusChange,
                    state: &state, manualGuideOwner: pending.manualGuideOwner)
        }
    }

    /// - Input: chat identifier.
    /// - Output: whether its last confirmed outcome is a failed write.
    /// - What: the warning remains during a retry and clears only on a successful write of the latest revision.
    /// - Dependencies: `sessions`.
    package func hasFailedWrite(sessionID: String) -> Bool {
        sessions.withLock { $0[Data(sessionID.utf8)]?.failed == true }
    }

    /// - Input: chat identifier; call off the UI actor.
    /// - Output: nil on read failure, not an empty draft; otherwise the latest snapshot available.
    /// - What: pending input wins over SQLite, including when reopening during a failed write.
    /// - Dependencies: `DatabaseManager.getSessionDraft`, `sessions`.
    package func load(sessionID: String) -> Snapshot? {
        let observed = sessions.withLock { state -> SessionState in
            let key = Data(sessionID.utf8)
            var current = state[key] ?? SessionState()
            // Never hydrate a same-ID replacement from an obsolete protected
            // pending edit or cache, even while its queued writer is paused.
            let pendingOwnerCurrent = manualGuideCurrent(current.pending?.manualGuideOwner)
            let savedOwnerCurrent = manualGuideCurrent(current.savedManualGuideOwner)
            if !pendingOwnerCurrent || !savedOwnerCurrent {
                if !pendingOwnerCurrent {
                    current.pending = nil
                    current.failedComposerEdit = nil
                    current.failed = false
                    current.revision &+= 1
                }
                current.saved = nil
                current.savedManualGuideOwner = nil
                state[key] = current
            }
            return current
        }
        if let pending = observed.pending {
            return pending.snapshot.withManualGuideReadWitness(pending.manualGuideOwner)
        }
        if let owner = observed.savedManualGuideOwner, let saved = observed.saved {
            // The exact write-stamp check above already proves this snapshot.
            // Never reread it as an ordinary session-ID draft and discard the
            // witness on which a detached load or derived API edit relies.
            return saved.withManualGuideReadWitness(owner)
        }
        let snapshot: Snapshot
        do {
            let row = try database.getSessionDraft(sessionId: sessionID)
            snapshot = Snapshot(text: row.text, attachmentsJSON: row.attachmentsJSON)
        } catch {
            AppLog.reportFailure("Read composer draft", error: Self.safeDatabaseFailure(error))
            return sessions.withLock {
                let pending = $0[Data(sessionID.utf8)]?.pending
                return manualGuideCurrent(pending?.manualGuideOwner)
                    ? pending?.snapshot.withManualGuideReadWitness(pending?.manualGuideOwner) : nil
            }
        }
        return sessions.withLock { state in
            var current = state[Data(sessionID.utf8)] ?? SessionState()
            if let pending = current.pending {
                return manualGuideCurrent(pending.manualGuideOwner)
                    ? pending.snapshot.withManualGuideReadWitness(pending.manualGuideOwner) : nil
            }
            guard current.revision == observed.revision else {
                return manualGuideCurrent(current.savedManualGuideOwner)
                    ? current.saved?.withManualGuideReadWitness(current.savedManualGuideOwner) : nil
            }
            current.saved = snapshot
            current.savedManualGuideOwner = nil
            state[Data(sessionID.utf8)] = current
            return snapshot
        }
    }

    /// - Input: chat and the result of loading it.
    /// - Output: pending or most recent confirmed snapshot if available.
    /// - What: rechecks after crossing onto the UI actor, in case an edit arrived meanwhile.
    /// - Dependencies: `sessions`.
    package func snapshotToRestore(sessionID: String, loaded: Snapshot?) -> Snapshot? {
        sessions.withLock { state in
            let current = state[Data(sessionID.utf8)]
            if let pending = current?.pending {
                return manualGuideCurrent(pending.manualGuideOwner)
                    ? pending.snapshot.withManualGuideReadWitness(pending.manualGuideOwner) : nil
            }
            guard manualGuideCurrent(current?.savedManualGuideOwner) else { return nil }
            guard let loaded else { return nil }
            if let saved = current?.saved {
                return saved.withManualGuideReadWitness(current?.savedManualGuideOwner)
            }
            // A detached older load may outlive retirement of the pending
            // edit itself. Do not revive that raw snapshot after its witness
            // is stale just because there is no newer writer cache.
            return manualGuideCurrent(loaded.manualGuideReadWitness) ? loaded : nil
        }
    }

    /// - Input: raw composer text and attachments.
    /// - Output: normalized snapshot.
    /// - What: encodes attachments; empty text normalizes to nil.
    /// - Dependencies: `ChatDraftPayload.encode`.
    package static func makeSnapshot(text: String, images: [ClipboardImage], files: [FileInfo]) -> Snapshot {
        Snapshot(text: text.isEmpty ? nil : text,
                 attachmentsJSON: ChatDraftPayload.encode(images: images, files: files))
    }

    /// - Input: new snapshot, owning chat, optional observer and locked session state.
    /// - Output: none; synchronously reserve a revision, then asynchronously write it.
    /// - What: publishes pending input and schedules work without waiting on SQLite.
    /// - Dependencies: `sessions`, `persist`.
    private func enqueue(sessionID: String, snapshot: Snapshot, onStatusChange: StatusChange?,
                         state: inout [Data: SessionState],
                         manualGuideOwner: ManualGuideChatPreviewReceipt? = nil,
                         completion: (@Sendable (Result<Snapshot, Error>) -> Void)? = nil) {
        var current = state[Data(sessionID.utf8)] ?? SessionState()
        current.revision &+= 1
        current.pending = Pending(snapshot: snapshot, inFlight: true, manualGuideOwner: manualGuideOwner)
        state[Data(sessionID.utf8)] = current
        let revision = current.revision
        let failureSink = AppLog.failureSink
        // GCD work items can outlive the caller's Swift task. Pass the callback
        // explicitly instead of installing task-local state on a dispatch worker.
        queue.async {
            let result = self.persist(sessionID: sessionID, snapshot: snapshot,
                                      revision: revision, keepForRetry: completion == nil,
                                      manualGuideOwner: manualGuideOwner,
                                      onStatusChange: onStatusChange, failureSink: failureSink)
            completion?(result)
        }
    }

    /// - Input: a specific queued revision and its immutable data.
    /// - Output: committed snapshot or the sanitized error for this specific write.
    /// - What: old writes cannot clear a newer pending snapshot or its warning.
    /// - Dependencies: `DatabaseManager.setSessionDraft`, `AppLog`.
    private func persist(sessionID: String, snapshot: Snapshot, revision: UInt64,
                         keepForRetry: Bool, manualGuideOwner: ManualGuideChatPreviewReceipt?,
                         onStatusChange: StatusChange?,
                         failureSink: (@Sendable (String) -> Void)?) -> Result<Snapshot, Error> {
        let failure: PersistenceFailure?
        var committedOwner: ManualGuideChatPreviewReceipt?
        do {
            if let manualGuideOwner {
                committedOwner = try database.writeManualGuideDraft(sessionID: sessionID,
                    text: snapshot.text, attachmentsJSON: snapshot.attachmentsJSON, expected: manualGuideOwner)
                failure = committedOwner != nil ? nil : .manualGuideOwnerChanged
            } else {
                let updated = try database.setSessionDraft(
                    sessionId: sessionID, text: snapshot.text, attachmentsJSON: snapshot.attachmentsJSON)
                failure = updated ? nil : .sessionMissing
            }
        } catch {
            failure = Self.safeDatabaseFailure(error)
        }
        let statusChanged = sessions.withLock { state in
            guard var current = state[Data(sessionID.utf8)] else { return false }
            // A retired protected edit must not republish its snapshot into a
            // successor's cached state even when the physical write finished.
            if manualGuideOwner != nil && current.revision != revision { return false }
            if failure == nil {
                current.saved = snapshot
                current.savedManualGuideOwner = committedOwner
                current.failedComposerEdit = nil
            } else if keepForRetry {
                current.failedComposerEdit = Pending(snapshot: snapshot, inFlight: false,
                                                     manualGuideOwner: manualGuideOwner)
            }
            defer { state[Data(sessionID.utf8)] = current }
            guard current.revision == revision else { return false }
            let wasFailed = current.failed
            current.failed = current.failedComposerEdit != nil
            current.pending = current.failedComposerEdit
            return wasFailed != current.failed
        }
        if let failure, statusChanged || !keepForRetry {
            if let failureSink {
                failureSink(AppLog.failureLine(context: "Write composer draft", error: failure))
            } else {
                AppLog.reportFailure("Write composer draft", error: failure)
            }
        }
        if statusChanged, let onStatusChange {
            Task { @MainActor in onStatusChange() }
        }
        if let failure { return .failure(failure) }
        return .success(snapshot.withManualGuideReadWitness(committedOwner))
    }

    /// - Input: session id and replacement text from session.draft.
    /// - Output: the committed draft, or an error when reading or writing failed.
    /// - What: preserve the newest attachments and serialize the edit with composer writes.
    /// - Dependencies: load, sessions, enqueue.
    package func replaceText(sessionID: String, text: String) async throws -> Snapshot {
        guard let loaded = load(sessionID: sessionID) else {
            throw PersistenceFailure.databaseError("draft read failed")
        }
        return try await withCheckedThrowingContinuation { continuation in
            sessions.withLock { state in
                let current = state[Data(sessionID.utf8)]
                guard manualGuideCurrent(current?.pending?.manualGuideOwner),
                      manualGuideCurrent(current?.savedManualGuideOwner),
                      manualGuideCurrent(loaded.manualGuideReadWitness) else {
                    continuation.resume(throwing: PersistenceFailure.manualGuideOwnerChanged)
                    return
                }
                // An API edit cannot inherit uncommitted protected attachments
                // and queue a session-ID-only write behind their owned Add.
                // The caller may retry after the Add settles.
                guard current?.pending?.manualGuideOwner == nil,
                      current?.pending == nil
                        || (current?.savedManualGuideOwner == nil && loaded.manualGuideReadWitness == nil) else {
                    continuation.resume(throwing: PersistenceFailure.manualGuideWritePending)
                    return
                }
                let latest = current?.pending?.snapshot ?? current?.saved ?? loaded
                let owner = current?.pending != nil ? nil
                    : (current?.saved != nil ? current?.savedManualGuideOwner : loaded.manualGuideReadWitness)
                let snapshot = Snapshot(text: text.isEmpty ? nil : text, attachmentsJSON: latest.attachmentsJSON)
                enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: nil, state: &state,
                        manualGuideOwner: owner) { result in
                    continuation.resume(with: result)
                }
            }
        }
    }

    /// - Input: optional exact manual-guide read witness.
    /// - Output: false on changed or unavailable ownership.
    /// - What: validate owned pending/cache; ordinary drafts do no extra SQL.
    /// - Dependencies: physical chooser receipt, explicit database.
    private func manualGuideCurrent(_ owner: ManualGuideChatPreviewReceipt?) -> Bool {
        guard let owner else { return true }
        do { return try database.isManualGuideChatPreviewCurrent(owner) }
        catch { return false } // Read failure revokes this optional ownership proof.
    }

    /// - Input: the underlying storage failure.
    /// - Output: diagnosis without SQLite statements, draft contents or attachment paths.
    /// - What: keeps the type while discarding error payloads that may disclose draft data.
    /// - Dependencies: `type(of:)`.
    private static func safeDatabaseFailure(_ error: Error) -> PersistenceFailure {
        .databaseError(String(reflecting: type(of: error)))
    }
}
