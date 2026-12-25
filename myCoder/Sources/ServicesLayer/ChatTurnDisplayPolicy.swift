import Foundation

/// Passive display policy, not the chat store or model context. All inputs
/// describe an already available immutable display snapshot. Nothing here
/// loads history, changes selection, scrolls, schedules work or releases data.
package enum ChatTurnDisplayPolicy {
    package static let userRequestLimit = 10
    package static let renderedCacheIdleInterval: Duration = .seconds(300)

    /// This generation belongs to the display, not to message generation.
    /// A newly mounted/rebound display must not accept an old cache receipt,
    /// including when the same chat is revisited or its project is relinked.
    package struct Owner: Equatable, Sendable {
        package let windowID: UUID
        package let chatID: String
        package let displayGeneration: UUID

        package init(windowID: UUID, chatID: String, displayGeneration: UUID) {
            self.windowID = windowID
            self.chatID = chatID
            self.displayGeneration = displayGeneration
        }
    }

    /// Outcome metadata is supplied by the owner for diagnostics only; it
    /// does not determine whether a structural user request is counted.
    package enum Completion: Equatable, Sendable {
        case complete
        case incomplete
        case unknown
    }

    package enum RowKind: Equatable, Sendable {
        case user(Completion)
        case response
        case other
    }

    package enum Protection: Hashable, Sendable {
        case visible
        case pinned
        case active
    }

    package struct Row: Equatable, Sendable {
        package let id: String
        package let kind: RowKind
        package let protection: Set<Protection>

        package init(id: String, kind: RowKind, protection: Set<Protection> = []) {
            self.id = id
            self.kind = kind
            self.protection = protection
        }
    }

    package enum TurnState: Equatable, Sendable {
        case complete
        case incomplete
        case unknown
        case unanchoredPrefix
    }

    /// Indices refer to precisely the input array. A sibling response or an
    /// auxiliary display row is never split from its user's retained turn.
    package struct Turn: Equatable, Sendable {
        package let userAnchorID: String?
        package let range: Range<Int>
        package let state: TurnState
        package let protection: Set<Protection>
    }

    package enum BoundaryStatus: Equatable, Sendable {
        /// Ten actual user anchors are known, or no earlier rows can exist.
        /// The terminal outcome of any retained request is irrelevant.
        case ready
        /// Fewer than ten user anchors known and preceding rows may exist.
        case earlierRowsNeeded
        /// The tail is not known to reach the end: retain all rows.
        case newerRowsNeeded
        /// The caller has not proved one contiguous span. IDs alone cannot
        /// reveal a missing interior page/response. No grouping is attempted.
        case continuityNotConfirmed
        /// Empty or duplicate identities cannot identify a safe projection.
        case invalidRows
    }

    package struct Projection: Equatable, Sendable {
        package let owner: Owner
        package let boundaryStatus: BoundaryStatus
        package let turns: [Turn]
        /// Rows for an initial paint only. Once older turns have been loaded
        /// into a mounted display, this list is not permission to discard them;
        /// a distinct current access/viewport receipt must permit cache release.
        package let initialRetainedRanges: [Range<Int>]
        /// Structurally anchored, outside the initial last-ten window, unprotected requests. These
        /// anchor IDs are candidates for releasing passive rendered cache,
        /// not commands to remove a row, history or any underlying data.
        package let olderUnprotectedRequestIDs: Set<String>

        package var hasUnanchoredPrefix: Bool {
            turns.first?.state == .unanchoredPrefix
        }

        package var knownUserRequestCount: Int {
            turns.lazy.filter { $0.userAnchorID != nil }.count
        }
    }

    /// - Input: ordered display rows, owner identity, explicit continuity and history boundaries.
    ///   Continuity is a caller receipt for the entire span, not inferred from IDs.
    ///   False means disjoint or unknown, so no grouping or release may be inferred.
    /// - Output: exact retained ranges and eligible older unprotected request identities.
    /// - What: group by user anchors, keep the last ten requests regardless of
    ///   terminal outcome, plus protected groups and any unanchored prefix.
    ///   Never invent a missing anchor or a missing structural boundary.
    /// - Dependencies: immutable caller-provided display metadata only.
    package static func project(
        rows: [Row],
        owner: Owner,
        contiguousRowsConfirmed: Bool,
        earlierRowsPossible: Bool,
        newerRowsPossible: Bool
    ) -> Projection {
        guard contiguousRowsConfirmed else {
            return Projection(
                owner: owner, boundaryStatus: .continuityNotConfirmed, turns: [],
                initialRetainedRanges: rows.isEmpty ? [] : [rows.indices],
                olderUnprotectedRequestIDs: []
            )
        }

        guard rows.allSatisfy({ !$0.id.isEmpty }),
              Set(rows.map(\.id)).count == rows.count else {
            return Projection(
                owner: owner, boundaryStatus: .invalidRows, turns: [],
                initialRetainedRanges: rows.isEmpty ? [] : [rows.indices],
                olderUnprotectedRequestIDs: []
            )
        }

        let turns = groupRows(rows, endKnown: !newerRowsPossible)
        let requestCount = turns.lazy.filter { $0.userAnchorID != nil }.count
        let boundaryStatus: BoundaryStatus
        if newerRowsPossible {
            boundaryStatus = .newerRowsNeeded
        } else if earlierRowsPossible && requestCount < userRequestLimit {
            boundaryStatus = .earlierRowsNeeded
        } else {
            boundaryStatus = .ready
        }

        // Every structural user anchor consumes one slot, including a failed,
        // stopped, unanswered or active request. Protected older groups stay
        // whole; an unanchored prefix cannot authorize a hidden group.
        // A snapshot that may lack newer rows cannot prove an old group lies
        // outside the actual latest ten requests.
        var remainingRequests = requestCount
        var retained: [Range<Int>] = []
        var hidden: Set<String> = []
        for turn in turns {
            if let anchorID = turn.userAnchorID {
                let olderThanLatestTen = remainingRequests > userRequestLimit
                remainingRequests -= 1
                if boundaryStatus == .ready && olderThanLatestTen, turn.protection.isEmpty {
                    hidden.insert(anchorID)
                    continue
                }
            }
            retained.append(turn.range)
        }

        return Projection(
            owner: owner, boundaryStatus: boundaryStatus, turns: turns,
            initialRetainedRanges: retained, olderUnprotectedRequestIDs: hidden
        )
    }

    /// - Input: a caller-confirmed contiguous ordered display span.
    /// - Output: nonoverlapping original row ranges, one per user anchor or prefix.
    /// - What: each new user row closes the preceding group; never skips a row.
    /// - Dependencies: caller's explicit tail boundary and row metadata.
    private static func groupRows(_ rows: [Row], endKnown: Bool) -> [Turn] {
        var turns: [Turn] = []
        var start = 0
        for index in rows.indices {
            if case .user = rows[index].kind, index > start {
                turns.append(turn(rows: rows[start..<index], endKnown: true))
                start = index
            }
        }
        if start < rows.count {
            turns.append(turn(rows: rows[start..<rows.count], endKnown: endKnown))
        }
        return turns
    }

    /// - Input: one contiguous, nonempty group of ordered rows.
    /// - Output: its exact original range, anchor, state and union of protections.
    /// - What: compute diagnostic outcome metadata separately from structural
    ///   membership. Every actual user anchor counts as a request, regardless
    ///   of outcome, whether a response exists, or whether it is active.
    /// - Dependencies: the caller's explicit completion and row metadata.
    private static func turn(rows: ArraySlice<Row>, endKnown: Bool) -> Turn {
        let protection = rows.reduce(into: Set<Protection>()) { $0.formUnion($1.protection) }
        guard let first = rows.first, case .user(let completion) = first.kind else {
            return Turn(userAnchorID: nil, range: rows.startIndex..<rows.endIndex,
                        state: .unanchoredPrefix, protection: protection)
        }

        let state: TurnState
        switch completion {
        case .incomplete:
            state = .incomplete
        case .unknown:
            state = .unknown
        case .complete:
            // Active display metadata contradicts a possibly stale complete
            // marker. This diagnostic state never determines membership.
            if endKnown, !protection.contains(.active), rows.contains(where: { $0.kind == .response }) {
                state = .complete
            } else {
                state = .unknown
            }
        }
        return Turn(userAnchorID: first.id, range: rows.startIndex..<rows.endIndex,
                    state: state, protection: protection)
    }

    package struct RenderedCacheReceipt: Equatable, Sendable {
        package let owner: Owner
        package let userAnchorID: String
        /// Latest actual passive view/access of ANY row in this whole turn,
        /// not a message timestamp or creation of a cache entry. Missing access
        /// time is denied, and reaccess must replace the caller's receipt.
        package let lastViewedAt: ContinuousClock.Instant?

        package init(owner: Owner, userAnchorID: String, lastViewedAt: ContinuousClock.Instant?) {
            self.owner = owner
            self.userAnchorID = userAnchorID
            self.lastViewedAt = lastViewedAt
        }
    }

    /// - Input: current immutable projection, the cache's actual access receipt,
    ///   current display identity, viewport, search/seek and union of current turn protections.
    /// - Output: eligibility to release passive rendered/cache data only.
    /// - What: fail closed on stale owner, missing or backwards time, uncertain
    ///   bottom, search/seek, protected or structurally unproved/retained request.
    /// - Dependencies: the caller's monotonic clock; no timer or side effect.
    package static func mayReleaseRenderedCache(
        _ receipt: RenderedCacheReceipt,
        from projection: Projection,
        currentOwner: Owner,
        confirmedBottom: Bool,
        searchingOrSeeking: Bool,
        currentProtection: Set<Protection>,
        now: ContinuousClock.Instant
    ) -> Bool {
        guard projection.owner == currentOwner, receipt.owner == currentOwner,
              projection.boundaryStatus == .ready,
              confirmedBottom, !searchingOrSeeking, currentProtection.isEmpty,
              projection.olderUnprotectedRequestIDs.contains(receipt.userAnchorID),
              let viewedAt = receipt.lastViewedAt, now >= viewedAt else {
            return false
        }
        return viewedAt.duration(to: now) >= renderedCacheIdleInterval
    }
}
