import Foundation

/// A user directive that arrived while a turn was already running, in
/// orchestrator mode. It is shown in the chat immediately, assessed against
/// the current work state, and then either run in a parallel sub-agent,
/// deferred to a checkpoint, or handed to the normal message queue.
///
/// Invariant: a task is never dropped. It is either queued or in a terminal
/// status (`done`, `failed`, `cancelled`).
struct ExpectedTask: Identifiable {
    enum Status: String, Codable, CaseIterable {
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

    enum Disposition: String, Codable {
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

    let id: UUID
    let sessionID: String
    let text: String
    let files: [FileInfo]
    let images: [ClipboardImage]
    let createdAt: Date
    var status: Status
    var disposition: Disposition
    /// Human-readable explanation of the decision, shown on the card.
    var reason: String?
    /// Files the directive is expected to touch.
    var targetFiles: Set<String>
    /// Target files that already overlap the running turn (or its plan).
    var conflictFiles: Set<String>
    /// Child chat that runs this task, when it was dispatched.
    var childSessionID: String?
    /// Verifier chat, when the result needed a check.
    var verifySessionID: String?
    var verifyRequired: Bool
    var finishedAt: Date?

    init(id: UUID = UUID(),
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
         finishedAt: Date? = nil) {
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
    }

    var isTerminal: Bool { ExpectedTaskStatusLogic.isTerminal(status) }
}
