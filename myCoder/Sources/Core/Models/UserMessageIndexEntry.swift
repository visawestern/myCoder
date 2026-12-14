import Foundation

/// One user message of a whole chat session.
///
/// The navigator must list every question the user ever asked, not only the
/// page that is currently materialised in the feed. The index is built from a
/// lightweight database query and kept in memory by `MessageStore`.
///
/// - `id`: stable message id used to scroll and to merge live updates.
/// - `ordinal`: 1-based number across the WHOLE session (never resets when an
///   older page is prepended).
/// - `preview`: already-normalised short text for the hover tooltip.
package struct UserMessageIndexEntry: Identifiable, Equatable, Sendable {
    package let id: String
    package let ordinal: Int
    package let preview: String

    package init(id: String, ordinal: Int, preview: String) {
        self.id = id
        self.ordinal = ordinal
        self.preview = preview
    }
}

/// One lightweight row returned by the session index query: the message id and
/// only the beginning of its text, so a megabyte paste never has to be read
/// just to draw a 100-character tooltip.
package struct UserMessageIndexRecord: Equatable, Sendable {
    package let id: String
    package let contentPrefix: String
    /// True when the stored text is longer than `contentPrefix`.
    package let isTruncated: Bool

    package init(id: String, contentPrefix: String, isTruncated: Bool) {
        self.id = id
        self.contentPrefix = contentPrefix
        self.isTruncated = isTruncated
    }
}
