import Foundation
import MyCoderCore

/// The feed, chat and workspace visits that supplied the displayed prompt.
package struct RetryDialogVisit: Equatable, Sendable {
    package let sessionID: String
    private let feed: ObjectIdentifier
    private let feedVisit: UUID
    private let selectionEpoch: UInt64
    private let workspaceVisit: UUID

    package init(sessionID: String, feed: ObjectIdentifier, feedVisit: UUID,
                 selectionEpoch: UInt64, workspaceVisit: UUID) {
        self.sessionID = sessionID
        self.feed = feed
        self.feedVisit = feedVisit
        self.selectionEpoch = selectionEpoch
        self.workspaceVisit = workspaceVisit
    }
}

/// One presentation of a retry request, not merely the source row.
package struct RetryConfirmation: Identifiable {
    package struct ID: Hashable, Sendable {
        package let messageID: String
        fileprivate let nonce = UUID()
    }

    package let id: ID
    package let visit: RetryDialogVisit
    package let prompt: String
    package let files: [FileInfo]
    package let images: [ClipboardImage]

    package init(messageID: String, visit: RetryDialogVisit, prompt: String, files: [FileInfo], images: [ClipboardImage]) {
        self.id = ID(messageID: messageID)
        self.visit = visit
        self.prompt = prompt
        self.files = files
        self.images = images
    }
}

/// Owns the one pending modal. Its action and dismissal use the same receipt.
package struct ChatRetryDialog {
    package private(set) var current: RetryConfirmation?

    package init() {}

    /// - Input: the prompt snapshot to show.
    /// - Output: none.
    /// - What: leaves the item already presented by SwiftUI unchanged.
    /// - Dependencies: RetryConfirmation.
    package mutating func offer(_ proposal: RetryConfirmation) {
        guard current == nil else { return }
        current = proposal
    }

    /// - Input: the item this presentation is showing.
    /// - Output: true only while that exact item is pending.
    /// - What: scopes the presentation binding to its original receipt.
    /// - Dependencies: RetryConfirmation.ID.
    package func isPresenting(_ id: RetryConfirmation.ID?) -> Bool {
        guard let id else { return false }
        return current?.id == id
    }

    /// - Input: receipt of the button or dismissal that ran.
    /// - Output: the exact pending item, only once.
    /// - What: rejects a late callback without clearing a newer modal.
    /// - Dependencies: RetryConfirmation.ID.
    @discardableResult
    package mutating func take(matching id: RetryConfirmation.ID) -> RetryConfirmation? {
        guard let pending = current, pending.id == id else { return nil }
        current = nil
        return pending
    }

    /// - Input: presented item and current panel visit.
    /// - Output: the authorized prompt only if its modal and original visit still match.
    /// - What: retires obsolete consent without offering its prompt to a different chat.
    /// - Dependencies: take, RetryDialogVisit.
    package mutating func confirm(matching id: RetryConfirmation.ID, currentVisit: RetryDialogVisit?) -> RetryConfirmation? {
        guard let pending = take(matching: id), pending.visit == currentVisit else { return nil }
        return pending
    }
}
