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
    /// The actual created_at value read by the local session index.
    /// Never substituted with a live/imported Message.timestamp.
    package let recordedAt: Date?

    package init(id: String, ordinal: Int, preview: String, recordedAt: Date? = nil) {
        self.id = id
        self.ordinal = ordinal
        self.preview = preview
        self.recordedAt = recordedAt
    }

    /// - Input: the stored date, if known.
    /// - Output: an unambiguous UTC date/time string or nil.
    /// - What: displays the database value, not a model event or the time the chat opened.
    /// - Dependencies: Date.ISO8601FormatStyle.
    package var recordedAtUTC: String? {
        guard let recordedAt,
              (-62_135_596_800.0...253_402_300_799.0).contains(recordedAt.timeIntervalSince1970) else {
            return nil
        }
        return Date.ISO8601FormatStyle(timeZone: .gmt).format(recordedAt)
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
    package let recordedAt: Date?

    package init(id: String, contentPrefix: String, isTruncated: Bool, recordedAt: Date? = nil) {
        self.id = id
        self.contentPrefix = contentPrefix
        self.isTruncated = isTruncated
        self.recordedAt = recordedAt
    }
}
