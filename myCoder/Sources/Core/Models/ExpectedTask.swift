import Foundation

/// A user directive that arrived while a turn was already running, in
/// orchestrator mode. It is shown in the chat immediately, assessed against
/// the current work state, and then either run in a parallel sub-agent,
/// deferred to a checkpoint, or handed to the normal message queue.
///
/// Invariant: a task is never dropped. It is either queued or in a terminal
/// status (`done`, `failed`, `cancelled`).
package struct ExpectedTask: Identifiable {
    package enum Status: String, Codable, CaseIterable {
        /// Received, not assessed yet.
        case pending
        /// The orchestrator is deciding what to do with it.
        case assessing
        /// Running in a parallel sub-agent.
        case runningParallel
        /// The sub-agent finished; an independent verifier checks it.
        case verifying
        /// Waiting for a checkpoint (file overlap, concurrency limit, ...).
        case deferred
        /// Handed to the normal message queue of the main flow.
        case queuedInline
        case done
        case failed
        case cancelled
        /// The app quit while it was in flight; it is re-assessed on load.
        case interrupted
    }

    package enum Disposition: String, Codable {
        /// Run in a parallel read-only sub-agent.
        case parallel
        /// Wait until the running turn reaches a checkpoint.
        case deferToCheckpoint
        /// Go through the normal message queue.
        case inline
        /// Informational: feed it to the next turn as a note.
        case noteOnly
        /// Too risky or too ambiguous: the user decides.
        case askUser
        case none
    }

    /// Условие отложенной отправки (директива владельца 2026-12-11):
    /// задача остаётся в очереди с пометкой, при каких обстоятельствах
    /// её отправлять; снятие из очереди — только фактической отправкой
    /// при наступлении условия, а не переоценкой планировщиком.
    package enum DeferTrigger: String, Codable {
        /// Выполнить в основном потоке, когда текущий ход завершится
        /// (чат свободен: не стримится и нет текущего инструмента).
        case afterMainTurn = "after_main_turn"
    }

    package let id: UUID
    package let sessionID: String
    package let text: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]
    package let createdAt: Date
    package var status: Status
    package var disposition: Disposition
    /// Human-readable explanation of the decision, shown on the card.
    package var reason: String?
    /// Files the directive is expected to touch.
    package var targetFiles: Set<String>
    /// Target files that already overlap the running turn (or its plan).
    package var conflictFiles: Set<String>
    /// Child chat that runs this task, when it was dispatched.
    package var childSessionID: String?
    /// Verifier chat, when the result needed a check.
    package var verifySessionID: String?
    package var verifyRequired: Bool
    package var finishedAt: Date?
    /// Условие отложенной отправки; nil — условия нет (обычная переоценка).
    package var deferTrigger: DeferTrigger?

    package init(id: UUID = UUID(),
         sessionID: String,
         text: String,
         files: [FileInfo] = [],
         images: [ClipboardImage] = [],
         createdAt: Date = Date(),
         status: Status = .pending,
         disposition: Disposition = .none,
         reason: String? = nil,
         targetFiles: Set<String> = [],
         conflictFiles: Set<String> = [],
         childSessionID: String? = nil,
         verifySessionID: String? = nil,
         verifyRequired: Bool = true,
         finishedAt: Date? = nil,
         deferTrigger: DeferTrigger? = nil) {
        self.id = id
        self.sessionID = sessionID
        self.text = text
        self.files = files
        self.images = images
        self.createdAt = createdAt
        self.status = status
        self.disposition = disposition
        self.reason = reason
        self.targetFiles = targetFiles
        self.conflictFiles = conflictFiles
        self.childSessionID = childSessionID
        self.verifySessionID = verifySessionID
        self.verifyRequired = verifyRequired
        self.finishedAt = finishedAt
        self.deferTrigger = deferTrigger
    }

    package var isTerminal: Bool { ExpectedTaskStatusLogic.isTerminal(status) }
}
