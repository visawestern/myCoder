import Foundation

/// Immutable persisted interval identity. This is a logical display range, not
/// a resident message array, and cannot itself authorize an operational action.
package struct PassiveVisualHistoryInterval: Sendable {
    package let sessionID: String
    package let sessionDirectory: String
    package let projectRoot: String
    package let generation: DatabaseStartupReadReceipt
    package let userAnchors: [LocalDisplayHistoryPosition]
    package let precedingUser: LocalDisplayHistoryPosition?
    package let lower: LocalDisplayHistoryPosition?
    package let upper: LocalDisplayHistoryPosition?
    package let rowCount: Int
    let readStamp: PassiveVisualHistoryReadStamp
    let intervalID: UUID
}

package enum PassiveVisualHistoryPageDirection: Equatable, Sendable {
    case older
    case newer
}

/// Issued only by a successful page read for the exact immutable interval.
/// Index is its logical ordinal, not SQLite OFFSET or a canonical feed index.
package struct PassiveVisualHistoryCursor: Sendable {
    package let position: LocalDisplayHistoryPosition
    package let index: Int
    let intervalID: UUID
}

/// Opaque receipt issued with an actual saved visual page row. It is scoped
/// to the immutable interval and exact persisted key/ordinal; the eligibility
/// bit is true only when the page budget omitted independently bounded prose.
/// It does not authorize any operational message action.
package struct PassiveVisualHistoryRowReceipt: Equatable, Sendable {
    let position: LocalDisplayHistoryPosition
    package let index: Int
    let intervalID: UUID
    let allowsIndividualRead: Bool

    /// - Input: two issued row receipts.
    /// - Output: true only for the same exact interval, position and eligibility.
    /// - What: never treat canonically equivalent Unicode IDs as identical.
    /// - Dependencies: UUID, ordinal and exactPosition.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.intervalID == rhs.intervalID && lhs.index == rhs.index
            && lhs.allowsIndividualRead == rhs.allowsIndividualRead
            && PassiveVisualHistorySQL.exactPosition(lhs.position, rhs.position)
    }
}

/// Source-side row, before the ordinary prose sanitizer. Only explicitly
/// requested viewport text/fallback payload may be present. Other native parts
/// and metadata bodies never cross this boundary.
package struct PassiveVisualHistoryStoredRow: Sendable {
    package let index: Int
    package let position: LocalDisplayHistoryPosition
    package let role: String
    package let finished: Bool
    package let streaming: Bool
    package let hasMetadata: Bool
    package let needsMaterialization: Bool
    package let receipt: PassiveVisualHistoryRowReceipt
    package let canReadVisibleTextIndividually: Bool
    package let fallback: String?
    package let textParts: [String]
}

package struct PassiveVisualHistoryStoredPage: Sendable {
    package let rows: [PassiveVisualHistoryStoredRow]
    package let olderCursor: PassiveVisualHistoryCursor?
    package let newerCursor: PassiveVisualHistoryCursor?
}

/// An actual raw canonical resident key, not a rendered or folded message.
package struct PassiveVisualHistoryResidentKey: Equatable, Sendable {
    package let id: String
    package let role: String

    /// - Input: one actual raw resident ID and role.
    /// - Output: immutable exact metadata key.
    /// - What: no normalization, timestamp assumption or payload.
    /// - Dependencies: stored String values.
    package init(id: String, role: String) {
        self.id = id
        self.role = role
    }

    /// - Input: two raw history keys.
    /// - Output: true only for the same exact ID bytes and role.
    /// - What: canonical-equivalent Swift strings cannot alias storage identity.
    /// - Dependencies: String.UTF8View.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id.utf8.elementsEqual(rhs.id.utf8) && lhs.role.utf8.elementsEqual(rhs.role.utf8)
    }
}

/// Opaque receipt for one contiguous, owned saved predecessor page and its
/// fully verified resident suffix. It is not authorization to act on a
/// saved message; it only fences explicit local UI navigation materialization.
package struct PassiveVisualHistoryAdjacentPrefixReceipt: Sendable {
    let intervalID: UUID
    let residentSuffix: [PassiveVisualHistoryResidentKey]
    let prefix: [PassiveVisualHistoryResidentKey]
    package let residentWindowStart: Int
    let expectedHasMore: Bool

    package var rowCount: Int { prefix.count }
}

package struct PassiveVisualHistoryStoredAdjacentPrefix: Sendable {
    package let page: PassiveVisualHistoryStoredPage
    package let receipt: PassiveVisualHistoryAdjacentPrefixReceipt
}

/// Startup receipt identifies a prepared connection, not its write epoch.
/// Reject mixed pages on either an observed same/other connection write.
struct PassiveVisualHistoryReadStamp: Equatable, Sendable {
    let totalChanges: Int
    let dataVersion: Int64
}
