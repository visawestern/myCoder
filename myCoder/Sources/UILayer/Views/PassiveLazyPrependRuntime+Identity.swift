import Foundation
import MyCoderServices

/// Immutable passive publication values and exact ordered identity validation.
extension PassiveLazyPrependRuntime {
    package struct Publication: Equatable {
        package let scope: Scope
        package let stamp: PassiveLazyPrependStamp
        package let rawIDs: [String]
        package let displayedIDs: [String]
        package let structuralRevision: UUID?

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.scope == rhs.scope && lhs.stamp == rhs.stamp && lhs.structuralRevision == rhs.structuralRevision
                && PassiveLazyPrependRuntime.exact(lhs.rawIDs, rhs.rawIDs)
                && PassiveLazyPrependRuntime.exact(lhs.displayedIDs, rhs.displayedIDs)
        }
    }

    package struct ResidentReveal {
        package let requestID: UUID
        package let window: PassiveChatPresentationWindow
        package let originalAnchor: PassiveLazyNativeRowSample
    }

    /// - Input: two persisted IDs. - Output: byte-exact identity.
    /// - What: rejects Unicode canonical aliases. - Dependencies: String.UTF8View.
    nonisolated static func exactID(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf8.elementsEqual(rhs.utf8)
    }

    /// - Input: ordered ID lists. - Output: byte-exact equality.
    /// - What: no canonical-equivalent aliasing. - Dependencies: exactID.
    nonisolated static func exact(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { exactID($0.0, $0.1) }
    }

    /// - Input: one bounded list. - Output: exact unique valid row identities.
    /// - What: prevents duplicate and oversize provenance. - Dependencies: UTF8, Set.
    nonisolated static func valid(_ ids: [String]) -> Bool {
        !ids.isEmpty && ids.count <= 4096 && Set(ids).count == ids.count
            && ids.allSatisfy { !$0.isEmpty && $0.utf8.count <= 1024 && !$0.utf8.contains(0) }
    }

    /// - Input: projected and canonical IDs. - Output: exact ordered subsequence.
    /// - What: no hidden projection authority inferred. - Dependencies: exactID.
    nonisolated static func ordered(_ displayed: [String], in raw: [String]) -> Bool {
        var index = 0
        for id in raw where index < displayed.count {
            if exactID(id, displayed[index]) { index += 1 }
        }
        return index == displayed.count
    }

    /// - Input: previous and new IDs. - Output: true only for strict front insertion.
    /// - What: does not tolerate unrelated changes. - Dependencies: exact.
    nonisolated static func isStrictPrepend(_ old: [String], _ new: [String]) -> Bool {
        new.count > old.count && zip(new.suffix(old.count), old).allSatisfy { exactID($0.0, $0.1) }
    }
}
