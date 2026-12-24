import Foundation

/// Passive display policy, not the chat store or model context. All inputs
/// describe an already available immutable display snapshot. Nothing here
/// loads history, changes selection, scrolls, schedules work or releases data.
package enum ChatTurnDisplayPolicy {
    package static let completeTurnLimit = 10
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

    /// Completion must be supplied by the owner; it is not inferred from
    /// absence of streaming, a new user row, timestamps or a row count.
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
        /// Enough complete turns are known, or no earlier rows can exist.
        /// This does not imply that every retained turn is complete.
        case ready
        /// Fewer than ten complete turns known and preceding rows may exist.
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
        /// Only complete, outside the initial last-ten window, unprotected turns. These
        /// anchor IDs are candidates for releasing passive rendered cache,
        /// not commands to remove a row, history or any underlying data.
        package let olderCompleteTurnIDs: Set<String>

        package var hasUnanchoredPrefix: Bool {
            turns.first?.state == .unanchoredPrefix
        }

        package var knownCompleteTurnCount: Int {
            turns.lazy.filter { $0.state == .complete }.count
        }
    }

    /// - Input: ordered display rows, owner identity, explicit continuity and history boundaries.
    ///   Continuity is a caller receipt for the entire span, not inferred from IDs.
    ///   False means disjoint or unknown, so no grouping or release may be inferred.
    /// - Output: exact retained ranges and eligible older complete turn identities.
    /// - What: group by user anchors, keep the last ten known complete turns plus
    ///   all protected or unbounded/incomplete groups. Never invent a missing anchor.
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
                olderCompleteTurnIDs: []
            )
        }

        guard rows.allSatisfy({ !$0.id.isEmpty }),
              Set(rows.map(\.id)).count == rows.count else {
            return Projection(
                owner: owner, boundaryStatus: .invalidRows, turns: [],
                initialRetainedRanges: rows.isEmpty ? [] : [rows.indices],
                olderCompleteTurnIDs: []
            )
        }

        let turns = groupRows(rows, endKnown: !newerRowsPossible)
        let completeCount = turns.lazy.filter { $0.state == .complete }.count
        let boundaryStatus: BoundaryStatus
        if newerRowsPossible {
            boundaryStatus = .newerRowsNeeded
        } else if earlierRowsPossible && completeCount < completeTurnLimit {
            boundaryStatus = .earlierRowsNeeded
        } else {
            boundaryStatus = .ready
        }

        // Protect the ten *complete* turns even when additional protected
        // old turns or an unfinished tail increase the displayed row count.
        // A snapshot that may lack newer rows cannot prove an old turn is
        // outside the actual latest ten.
        var remainingComplete = completeCount
        var retained: [Range<Int>] = []
        var hidden: Set<String> = []
        for turn in turns {
            if turn.state == .complete {
                let olderThanLatestTen = remainingComplete > completeTurnLimit
                remainingComplete -= 1
                if boundaryStatus == .ready && olderThanLatestTen,
                   turn.protection.isEmpty, let anchorID = turn.userAnchorID {
                    hidden.insert(anchorID)
                    continue
                }
            }
            retained.append(turn.range)
        }

        return Projection(
            owner: owner, boundaryStatus: boundaryStatus, turns: turns,
            initialRetainedRanges: retained, olderCompleteTurnIDs: hidden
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
    /// - What: no anchor or no displayed response is never counted as a complete
    ///   user turn; an unknown tail boundary also cannot be counted complete.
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
            // marker. Keep that turn in addition to ten genuinely complete ones.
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
    ///   bottom, search/seek, protected or retained/unknown turn.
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
              projection.olderCompleteTurnIDs.contains(receipt.userAnchorID),
              let viewedAt = receipt.lastViewedAt, now >= viewedAt else {
            return false
        }
        return viewedAt.duration(to: now) >= renderedCacheIdleInterval
    }
}
