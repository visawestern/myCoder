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

        package init(text: String? = nil, attachmentsJSON: String? = nil) {
            self.text = text
            self.attachmentsJSON = attachmentsJSON
        }
    }

    package typealias StatusChange = @MainActor @Sendable () -> Void

    private struct Pending: Sendable {
        let snapshot: Snapshot
        var inFlight: Bool
    }

    private struct SessionState: Sendable {
        var revision: UInt64 = 0
        var saved: Snapshot?
        var pending: Pending?
        // A rejected API edit must not replace a failed local edit awaiting retry.
        var failedComposerEdit: Snapshot?
        var failed = false
    }

    private enum PersistenceFailure: Error {
        case sessionMissing
        case databaseError(String)
    }

    private let queue: DispatchQueue
    // An injected manager is captured once, not evaluated on a later GCD work item.
    // The default remains lazy so constructing unused process services does not open SQLite.
    private let explicitDatabase: DatabaseManager?
    private var database: DatabaseManager { explicitDatabase ?? .shared }
    private let sessions = Mutex<[String: SessionState]>([:])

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
            let current = state[sessionID] ?? SessionState()
            if let pending = current.pending {
                if pending.inFlight && pending.snapshot == snapshot { return }
            } else if current.saved == snapshot {
                return
            }
            enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: onStatusChange, state: &state)
        }
    }

    /// - Input: chat and optional failure status observer.
    /// - Output: none; enqueue clearing both values.
    /// - What: orders clearing with saves and remembers it as pending until committed.
    /// - Dependencies: `save(sessionID:snapshot:onStatusChange:)`.
    package func clear(sessionID: String, onStatusChange: StatusChange? = nil) {
        let empty = Snapshot()
        sessions.withLock { state in
            if let pending = state[sessionID]?.pending, pending.inFlight, pending.snapshot == empty { return }
            enqueue(sessionID: sessionID, snapshot: empty, onStatusChange: onStatusChange, state: &state)
        }
    }

    /// - Input: chat and optional failure status observer.
    /// - Output: none; queue a local retry only of that chat's current failed snapshot.
    /// - What: ignores in-flight or replaced results; never resends a message or calls a provider.
    /// - Dependencies: `sessions`, `enqueue`.
    package func retryFailedWrite(sessionID: String, onStatusChange: StatusChange? = nil) {
        sessions.withLock { state in
            guard let current = state[sessionID], current.failed,
                  let pending = current.pending, !pending.inFlight else { return }
            enqueue(sessionID: sessionID, snapshot: pending.snapshot, onStatusChange: onStatusChange, state: &state)
        }
    }

    /// - Input: chat identifier.
    /// - Output: whether its last confirmed outcome is a failed write.
    /// - What: the warning remains during a retry and clears only on a successful write of the latest revision.
    /// - Dependencies: `sessions`.
    package func hasFailedWrite(sessionID: String) -> Bool {
        sessions.withLock { $0[sessionID]?.failed == true }
    }

    /// - Input: chat identifier; call off the UI actor.
    /// - Output: nil on read failure, not an empty draft; otherwise the latest snapshot available.
    /// - What: pending input wins over SQLite, including when reopening during a failed write.
    /// - Dependencies: `DatabaseManager.getSessionDraft`, `sessions`.
    package func load(sessionID: String) -> Snapshot? {
        let observed = sessions.withLock { $0[sessionID] ?? SessionState() }
        if let pending = observed.pending { return pending.snapshot }
        let snapshot: Snapshot
        do {
            let row = try database.getSessionDraft(sessionId: sessionID)
            snapshot = Snapshot(text: row.text, attachmentsJSON: row.attachmentsJSON)
        } catch {
            AppLog.reportFailure("Read composer draft", error: Self.safeDatabaseFailure(error))
            return sessions.withLock { $0[sessionID]?.pending?.snapshot }
        }
        return sessions.withLock { state in
            var current = state[sessionID] ?? SessionState()
            if let pending = current.pending { return pending.snapshot }
            guard current.revision == observed.revision else { return current.saved }
            current.saved = snapshot
            state[sessionID] = current
            return snapshot
        }
    }

    /// - Input: chat and the result of loading it.
    /// - Output: pending or most recent confirmed snapshot if available.
    /// - What: rechecks after crossing onto the UI actor, in case an edit arrived meanwhile.
    /// - Dependencies: `sessions`.
    package func snapshotToRestore(sessionID: String, loaded: Snapshot?) -> Snapshot? {
        sessions.withLock { state in
            let current = state[sessionID]
            return current?.pending?.snapshot ?? loaded.flatMap { current?.saved ?? $0 }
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
                         state: inout [String: SessionState],
                         completion: (@Sendable (Result<Snapshot, Error>) -> Void)? = nil) {
        var current = state[sessionID] ?? SessionState()
        current.revision &+= 1
        current.pending = Pending(snapshot: snapshot, inFlight: true)
        state[sessionID] = current
        let revision = current.revision
        let failureSink = AppLog.failureSink
        // GCD work items can outlive the caller's Swift task. Pass the callback
        // explicitly instead of installing task-local state on a dispatch worker.
        queue.async {
            let result = self.persist(sessionID: sessionID, snapshot: snapshot,
                                      revision: revision, keepForRetry: completion == nil,
                                      onStatusChange: onStatusChange, failureSink: failureSink)
            completion?(result)
        }
    }

    /// - Input: a specific queued revision and its immutable data.
    /// - Output: committed snapshot or the sanitized error for this specific write.
    /// - What: old writes cannot clear a newer pending snapshot or its warning.
    /// - Dependencies: `DatabaseManager.setSessionDraft`, `AppLog`.
    private func persist(sessionID: String, snapshot: Snapshot, revision: UInt64,
                         keepForRetry: Bool, onStatusChange: StatusChange?,
                         failureSink: (@Sendable (String) -> Void)?) -> Result<Snapshot, Error> {
        let failure: PersistenceFailure?
        do {
            let updated = try database.setSessionDraft(
                sessionId: sessionID, text: snapshot.text, attachmentsJSON: snapshot.attachmentsJSON)
            failure = updated ? nil : .sessionMissing
        } catch {
            failure = Self.safeDatabaseFailure(error)
        }
        let statusChanged = sessions.withLock { state in
            guard var current = state[sessionID] else { return false }
            if failure == nil {
                current.saved = snapshot
                current.failedComposerEdit = nil
            } else if keepForRetry {
                current.failedComposerEdit = snapshot
            }
            defer { state[sessionID] = current }
            guard current.revision == revision else { return false }
            let wasFailed = current.failed
            current.failed = current.failedComposerEdit != nil
            current.pending = current.failedComposerEdit.map { Pending(snapshot: $0, inFlight: false) }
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
        return .success(snapshot)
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
                let current = state[sessionID]
                let latest = current?.pending?.snapshot ?? current?.saved ?? loaded
                let snapshot = Snapshot(text: text.isEmpty ? nil : text, attachmentsJSON: latest.attachmentsJSON)
                enqueue(sessionID: sessionID, snapshot: snapshot, onStatusChange: nil, state: &state) { result in
                    continuation.resume(with: result)
                }
            }
        }
    }

    /// - Input: the underlying storage failure.
    /// - Output: diagnosis without SQLite statements, draft contents or attachment paths.
    /// - What: keeps the type while discarding error payloads that may disclose draft data.
    /// - Dependencies: `type(of:)`.
    private static func safeDatabaseFailure(_ error: Error) -> PersistenceFailure {
        .databaseError(String(reflecting: type(of: error)))
    }
}
