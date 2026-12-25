import Foundation
import MyCoderCore
import MyCoderStorage

/// A UI-only window over an already canonical, transformed feed. A request
/// group is structural: user row + all following displayed rows up to the
/// next user row. Success/failure has no role in selecting the last ten.
/// This value owns IDs and reveal tickets, not transcript payloads, actions,
/// model context, storage writes, scrolling, or the active MessageStore.
package struct PassiveChatPresentationWindow {
    package typealias Owner = ChatTurnDisplayPolicy.Owner
    package static let structuralRequestLimit = 10

    package struct Evidence {
        package let owner: Owner
        /// Exact ordered displayed IDs built from the same canonical snapshot
        /// whose raw message span was independently verified in storage.
        package let canonicalDisplayIDs: [String]
        /// Exact suffix from the full canonical span receipt: latest ten user
        /// anchors plus protected/intervening older groups if required. Empty
        /// means no trim proof; never derive this by recounting display rows.
        package let retainedDisplayIDs: [String]
        package let protectedDisplayIDs: Set<String>
        package let exactStoredSuffixConfirmed: Bool
        package let confirmedBottom: Bool
        package let searchingOrSeeking: Bool
        private var freshOpeningConfirmed = false

        fileprivate var permitsInitialPresentation: Bool { confirmedBottom || freshOpeningConfirmed }

        // Internal fixture initializer. Production must consume a validated
        // full-tail receipt, never manufacture proof from arbitrary IDs.
        init(owner: Owner, canonicalDisplayIDs: [String], retainedDisplayIDs: [String],
                     protectedDisplayIDs: Set<String>, exactStoredSuffixConfirmed: Bool,
                     confirmedBottom: Bool, searchingOrSeeking: Bool) {
            self.owner = owner
            self.canonicalDisplayIDs = canonicalDisplayIDs
            self.retainedDisplayIDs = retainedDisplayIDs
            self.protectedDisplayIDs = protectedDisplayIDs
            self.exactStoredSuffixConfirmed = exactStoredSuffixConfirmed
            self.confirmedBottom = confirmedBottom
            self.searchingOrSeeking = searchingOrSeeking
        }

        /// - Input: the current canonical display and independently verified full raw SQL span.
        /// - Output: evidence deriving its suffix solely from the receipt, or nil on mismatch.
        /// - What: exact owner, root, source revision, hidden prefix and latest ten anchors
        ///   fence stale or fabricated structural scope; protected display IDs cannot hide.
        /// - Dependencies: PassiveStructuralSpanReceipt and immutable feed.
        package static func validated(
            receipt: PassiveStructuralSpanReceipt.Receipt, canonical: ChatFeedSnapshot,
            owner: Owner, projectRoot: String, sourceRevision: UUID,
            protectedDisplayIDs: Set<String>, confirmedBottom: Bool, searchingOrSeeking: Bool
        ) -> Evidence? {
            let ids = canonical.messages.map(\.id)
            let anchors = canonical.messages.lazy.filter { $0.role == .user }.map(\.id)
                .suffix(PassiveChatPresentationWindow.structuralRequestLimit)
            let hidden = receipt.hiddenDisplayedIDs
            guard receipt.owner == owner, receipt.owner.chatID.utf8.elementsEqual(owner.chatID.utf8),
                  receipt.projectRoot.utf8.elementsEqual(projectRoot.utf8), receipt.revision == sourceRevision,
                  exactIDs(receipt.canonicalDisplayedIDs, ids),
                  hidden.count < ids.count, exactIDs(hidden, Array(ids.prefix(hidden.count))),
                  anchors.count == PassiveChatPresentationWindow.structuralRequestLimit,
                  exactIDs(receipt.latestUserAnchors.map(\.id), Array(anchors)),
                  protectedDisplayIDs.allSatisfy({ protected in
                      ids.contains { $0.utf8.elementsEqual(protected.utf8) }
                  }), protectedDisplayIDs.isDisjoint(with: hidden) else { return nil }
            return Evidence(owner: owner, canonicalDisplayIDs: ids,
                            retainedDisplayIDs: Array(ids.dropFirst(hidden.count)),
                            protectedDisplayIDs: protectedDisplayIDs, exactStoredSuffixConfirmed: true,
                            confirmedBottom: confirmedBottom, searchingOrSeeking: searchingOrSeeking)
        }

        /// - Input: separately typed one-shot fresh-opening proof and its current scope.
        /// - Output: initial passive evidence, explicitly without physical bottom confirmation.
        /// - What: exact opening/source/DB generation/IDs; never infer a viewport.
        /// - Dependencies: PassiveFreshOpeningIntent.Proof.
        package static func validatedFreshOpening(
            proof: PassiveFreshOpeningIntent.Proof, canonical: ChatFeedSnapshot,
            scope: PassiveFreshOpeningIntent.Scope, sourceRevision: UUID,
            databaseGeneration: DatabaseStartupReadReceipt
        ) -> Evidence? {
            let coverage = proof.coverage
            let ids = canonical.messages.map(\.id)
            let anchors = canonical.messages.lazy.filter { $0.role == .user }.map(\.id)
                .suffix(PassiveChatPresentationWindow.structuralRequestLimit)
            let hidden = coverage.hiddenDisplayedIDs
            guard PassiveFreshOpeningIntent.sameScope(proof.scope, scope),
                  proof.sourceRevision == sourceRevision, proof.databaseGeneration == databaseGeneration,
                  coverage.owner == scope.owner,
                  coverage.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
                  coverage.revision == sourceRevision,
                  exactIDs(coverage.canonicalDisplayedIDs, ids), !hidden.isEmpty, hidden.count < ids.count,
                  exactIDs(hidden, Array(ids.prefix(hidden.count))),
                  anchors.count == PassiveChatPresentationWindow.structuralRequestLimit,
                  exactIDs(coverage.latestUserAnchors.map(\.id), Array(anchors)) else { return nil }
            var evidence = Evidence(owner: scope.owner, canonicalDisplayIDs: ids,
                                    retainedDisplayIDs: Array(ids.dropFirst(hidden.count)),
                                    protectedDisplayIDs: [], exactStoredSuffixConfirmed: true,
                                    confirmedBottom: false, searchingOrSeeking: false)
            evidence.freshOpeningConfirmed = true
            return evidence
        }

        /// - Input: two ID lists.
        /// - Output: true only for equal ordered UTF-8 bytes.
        /// - What: avoid canonical-equivalence alias in persisted identities.
        /// - Dependencies: String UTF-8 equality.
        private static func exactIDs(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
        }
    }

    /// Arm the real, owner-local viewport anchor before publishing the new
    /// presentation. This value does not itself move the native scroll view.
    package struct RevealPlan: Equatable {
        package let owner: Owner
        package let revision: UUID
        package let insertedIDs: [String]
        package let preserveVisibleAnchorID: String?
        package let targetID: String?
        fileprivate let newPrefixCount: Int
    }

    /// Await publication of these exact owner/revision/IDs before normal
    /// ScrollViewProxy navigation. A lazy target need not be mounted yet.
    package struct NavigationTicket: Equatable {
        package let owner: Owner
        package let revision: UUID
        package let targetID: String
    }

    package enum TargetResult: Equatable {
        case alreadyPresented(NavigationTicket)
        case reveal(RevealPlan)
        case requiresCanonicalSeek
        case needsVisibleAnchor
        case stalePresentation
    }

    private(set) package var owner: Owner
    private(set) package var revision: UUID
    private(set) package var canonicalIDs: [String]
    private(set) package var hiddenPrefixCount: Int
    private var turnRanges: [Range<Int>]
    private var exactIdentities: Bool

    package var presentedIDs: [String] { Array(canonicalIDs.dropFirst(hiddenPrefixCount)) }
    package var hasHiddenCanonicalRows: Bool { hiddenPrefixCount > 0 }

    /// - Input: transformed canonical feed and exact current structural-span evidence.
    /// - Output: one display visit, possibly with a proven whole-group prefix hidden.
    /// - What: require ten user anchors and full persisted suffix coverage. Never
    ///   trim a mid-turn prefix or a protected row. Missing proof keeps all rows.
    /// - Dependencies: ChatFeedSnapshot.
    package init(canonical: ChatFeedSnapshot, evidence: Evidence) {
        let ids = canonical.messages.map(\.id)
        let exact = Self.hasExactIdentities(ids, owner: evidence.owner)
        let candidate = Self.safePrefix(canonical: canonical, ids: ids, exact: exact,
                                        evidence: evidence, initial: true, acceptsFreshOpening: true)
        owner = evidence.owner
        revision = UUID()
        canonicalIDs = ids
        exactIdentities = exact
        hiddenPrefixCount = candidate.count
        turnRanges = candidate.turnRanges
    }

    /// - Input: same or updated canonical feed with independently refreshed evidence.
    /// - Output: new window value; caller can arm anchor before publication.
    /// - What: ordinary reconciliation only retains a previously hidden prefix;
    ///   re-hiding uses the separate verified idle path. Identity/continuity/protection changes fail open.
    ///   Revision is a material row-ID/prefix/owner receipt, not a body tick.
    /// - Dependencies: exact IDs and structural boundaries.
    package func reconciled(canonical: ChatFeedSnapshot, evidence: Evidence) -> Self {
        var next = self
        let ids = canonical.messages.map(\.id)
        let exact = Self.hasExactIdentities(ids, owner: evidence.owner)
        let candidate = Self.safePrefix(canonical: canonical, ids: ids, exact: exact, evidence: evidence, initial: false)
        let appendOnly = owner == evidence.owner && ids.starts(with: canonicalIDs)
        let proposed = appendOnly ? min(hiddenPrefixCount, candidate.count) : 0
        let retained = proposed == 0 || candidate.turnRanges.contains { $0.upperBound == proposed }
            ? proposed : 0
        if ids != canonicalIDs || retained != hiddenPrefixCount || owner != evidence.owner {
            next.revision = UUID()
        }
        next.owner = evidence.owner
        next.canonicalIDs = ids
        next.exactIdentities = exact
        next.hiddenPrefixCount = retained
        next.turnRanges = candidate.turnRanges
        return next
    }

    /// - Input: exact original authorized hidden prefix for this display.
    /// - Output: anchors of older whole groups that are now presented.
    /// - What: report only genuinely revealed resident groups inside the
    ///   original verified prefix; unknown/malformed boundaries deny idle trim.
    /// - Dependencies: canonical display identities and structural ranges.
    package func earlierRevealedGroupAnchors(baselineHiddenIDs: [String]) -> Set<String>? {
        guard let ranges = earlierRevealedRanges(baselineHiddenIDs: baselineHiddenIDs) else { return nil }
        return Set(ranges.map { canonicalIDs[$0.lowerBound] })
    }

    /// - Input: original prefix and actual native visible row IDs.
    /// - Output: only earlier revealed group anchors intersecting the viewport.
    /// - What: presentation membership alone does not prove the reader saw
    ///   a group; reject any nonpresented/foreign visibility identity.
    /// - Dependencies: exact canonical range and local native visibility receipt.
    package func visibleEarlierGroupAnchors(baselineHiddenIDs: [String],
                                            actualVisibleIDs: Set<String>) -> Set<String>? {
        guard let ranges = earlierRevealedRanges(baselineHiddenIDs: baselineHiddenIDs),
              !actualVisibleIDs.isEmpty, actualVisibleIDs.allSatisfy({ visible in
                  canonicalIDs.dropFirst(hiddenPrefixCount).contains { $0.utf8.elementsEqual(visible.utf8) }
              }) else { return nil }
        return Set(ranges.lazy.filter { range in
            canonicalIDs[range].contains { actualVisibleIDs.contains($0) }
        }.map { canonicalIDs[$0.lowerBound] })
    }

    /// - Input: fresh full-tail persisted evidence, original verified hidden prefix,
    ///   and group anchors authorized by the exact expired idle receipt.
    /// - Output: a new passive prefix publication, or nil when it cannot safely advance.
    /// - What: unlike ordinary monotone reconciliation, idle trim may hide only
    ///   previously revealed contiguous whole groups actually authorized by the
    ///   current idle receipt. Fresh protection/storage boundaries and the old
    ///   prefix limit may only reduce the requested hide. No data is deleted.
    /// - Dependencies: caller's one-shot idle deadline and revalidated native bottom.
    package func idleRehideCandidate(canonical: ChatFeedSnapshot, evidence: Evidence,
                                    baselineHiddenIDs: [String], authorizedGroupIDs: Set<String>) -> Self? {
        let ids = canonical.messages.map(\.id)
        guard exactIdentities, owner == evidence.owner,
              owner.chatID.utf8.elementsEqual(evidence.owner.chatID.utf8),
              ids.count == canonicalIDs.count,
              zip(ids, canonicalIDs).allSatisfy({ $0.0.utf8.elementsEqual($0.1.utf8) }),
              let ranges = earlierRevealedRanges(baselineHiddenIDs: baselineHiddenIDs),
              !authorizedGroupIDs.isEmpty, authorizedGroupIDs.allSatisfy({ id in
                  ranges.contains { canonicalIDs[$0.lowerBound].utf8.elementsEqual(id.utf8) }
              }) else { return nil }
        let candidate = Self.safePrefix(canonical: canonical, ids: ids, exact: exactIdentities,
                                        evidence: evidence, initial: true)
        guard candidate.count > hiddenPrefixCount, candidate.turnRanges == turnRanges else { return nil }
        var boundary = hiddenPrefixCount
        for range in ranges {
            guard range.lowerBound == boundary, range.upperBound <= candidate.count,
                  authorizedGroupIDs.contains(canonicalIDs[range.lowerBound]) else { break }
            boundary = range.upperBound
        }
        guard boundary > hiddenPrefixCount else { return nil }
        var next = self
        next.hiddenPrefixCount = boundary
        next.revision = UUID()
        return next
    }

    /// - Input: exact prior initial hidden canonical prefix.
    /// - Output: contiguous currently presented whole-group range list.
    /// - What: preserve original ownership/boundaries and refuse a newer or
    ///   malformed prefix that was not part of the original admission.
    /// - Dependencies: canonical IDs and validated structural turn boundaries.
    private func earlierRevealedRanges(baselineHiddenIDs: [String]) -> [Range<Int>]? {
        let boundary = baselineHiddenIDs.count
        guard exactIdentities, boundary > 0, boundary < canonicalIDs.count,
              boundary >= hiddenPrefixCount,
              zip(baselineHiddenIDs, canonicalIDs.prefix(boundary)).allSatisfy({
                  $0.0.utf8.elementsEqual($0.1.utf8)
              }), turnRanges.contains(where: { $0.upperBound == boundary }),
              hiddenPrefixCount == 0 || turnRanges.contains(where: { $0.upperBound == hiddenPrefixCount })
              else { return nil }
        return turnRanges.filter { $0.lowerBound >= hiddenPrefixCount && $0.upperBound <= boundary }
    }

    /// - Input: the same exact canonical display visit and row IDs.
    /// - Output: visible suffix retaining original row values, keys and order.
    /// - What: stale owner/changed IDs fail open. The first clipped separator
    ///   is nil because its predecessor is not displayed.
    /// - Dependencies: ChatFeedSnapshot.
    package func presentation(canonical: ChatFeedSnapshot, owner: Owner) -> ChatFeedSnapshot {
        guard self.owner == owner, canonical.messages.lazy.map(\.id).elementsEqual(canonicalIDs),
              hiddenPrefixCount > 0, canonical.separators.count == canonical.count else { return canonical }
        var separators = Array(canonical.separators.dropFirst(hiddenPrefixCount))
        if !separators.isEmpty { separators[0] = nil }
        return ChatFeedSnapshot(messages: Array(canonical.messages.dropFirst(hiddenPrefixCount)),
                                pairKeys: canonical.pairKeys, lastMessageID: canonical.lastMessageID,
                                separators: separators)
    }

    /// - Input: exact owner, revision, actual visible anchor ID, whole-group page size.
    /// - Output: pending adjacent-prefix reveal, or nil.
    /// - What: reveal resident hidden rows before requesting older storage.
    /// - Dependencies: exact canonical row order.
    package func planOlderTurns(owner: Owner, revision: UUID, preserving visibleAnchorID: String,
                                count: Int = 1) -> RevealPlan? {
        guard exactIdentities, owner == self.owner, revision == self.revision, count > 0,
              hasHiddenCanonicalRows, isPresented(visibleAnchorID) else { return nil }
        let hidden = turnRanges.prefix { $0.upperBound <= hiddenPrefixCount }
        guard !hidden.isEmpty, hidden.last?.upperBound == hiddenPrefixCount,
              let lower = hidden.suffix(count).first?.lowerBound else { return nil }
        return makePlan(lower: lower, anchor: visibleAnchorID, target: nil)
    }

    /// - Input: navigator/focus target and actual current native anchor ID.
    /// - Output: already presented, pending reveal, stale or canonical seek.
    /// - What: materialize the target's whole group and all intervening hidden
    ///   resident rows before ordinary proxy navigation.
    /// - Dependencies: exact canonical row order.
    package func planTarget(_ targetID: String, owner: Owner, revision: UUID,
                            preserving visibleAnchorID: String?) -> TargetResult {
        guard exactIdentities, owner == self.owner, revision == self.revision else { return .stalePresentation }
        guard let index = canonicalIDs.firstIndex(of: targetID) else { return .requiresCanonicalSeek }
        if index >= hiddenPrefixCount {
            return .alreadyPresented(NavigationTicket(owner: owner, revision: revision, targetID: targetID))
        }
        guard let anchor = visibleAnchorID, isPresented(anchor) else { return .needsVisibleAnchor }
        guard let turn = turnRanges.first(where: { $0.contains(index) }),
              let plan = makePlan(lower: turn.lowerBound, anchor: anchor, target: targetID) else {
            return .stalePresentation
        }
        return .reveal(plan)
    }

    /// - Input: an explicit user target where old reading displacement is not preserved.
    /// - Output: pending reveal tied to current exact publication (no fake native anchor).
    /// - What: explicit target navigation needs no invented reader anchor but still waits actual publication.
    /// - Dependencies: verified structural ranges and exact identity.
    package func planExplicitTarget(_ targetID: String, owner: Owner, revision: UUID) -> TargetResult {
        guard exactIdentities, owner == self.owner, revision == self.revision else { return .stalePresentation }
        guard let index = canonicalIDs.firstIndex(of: targetID) else { return .requiresCanonicalSeek }
        if index >= hiddenPrefixCount {
            return .alreadyPresented(NavigationTicket(owner: owner, revision: revision, targetID: targetID))
        }
        guard let turn = turnRanges.first(where: { $0.contains(index) }),
              let plan = makePlan(lower: turn.lowerBound, anchor: nil, target: targetID) else {
            return .stalePresentation
        }
        return .reveal(plan)
    }

    /// - Input: immutable plan after native anchor is armed (or explicit target intent).
    /// - Output: accepted reveal; stale plans return false without a change.
    /// - What: only reduce hidden prefix and rotate the publication revision.
    /// - Dependencies: owner/revision and exact structural IDs.
    package mutating func commit(_ plan: RevealPlan) -> Bool {
        guard exactIdentities, plan.owner == owner, plan.revision == revision,
              let expected = makePlan(lower: plan.newPrefixCount, anchor: plan.preserveVisibleAnchorID,
                                      target: plan.targetID), plan == expected else { return false }
        hiddenPrefixCount = plan.newPrefixCount
        revision = UUID()
        return true
    }

    /// - Input: target after canonical seek or reveal commit.
    /// - Output: ticket tied to the current exact presented IDs.
    /// - What: allow only a present exact identity; no scroll action.
    /// - Dependencies: window owner/revision and presented IDs.
    package func navigationTicket(targetID: String) -> NavigationTicket? {
        guard exactIdentities, isPresented(targetID) else { return nil }
        return NavigationTicket(owner: owner, revision: revision, targetID: targetID)
    }

    /// - Input: ticket and exact IDs emitted by the real feed for its published revision.
    /// - Output: true only for the actual matching presentation.
    /// - What: actual lazy target materialization and viewport visibility must
    ///   be checked by the normal UI after navigating.
    /// - Dependencies: exact identity and presentation range.
    package func mayNavigate(_ ticket: NavigationTicket, publishedOwner: Owner,
                             publishedRevision: UUID, publishedIDs: [String]) -> Bool {
        exactIdentities && ticket.owner == owner && ticket.revision == revision
            && publishedOwner == owner && publishedRevision == revision
            && publishedIDs.elementsEqual(canonicalIDs.dropFirst(hiddenPrefixCount))
            && isPresented(ticket.targetID)
    }

    /// - Input: ordered canonical IDs and owner.
    /// - Output: whether owner and all IDs have exact usable identities.
    /// - What: reject empty or duplicate messages or missing owner chat.
    /// - Dependencies: Set and byte-level ID equality.
    private static func hasExactIdentities(_ ids: [String], owner: Owner) -> Bool {
        !owner.chatID.isEmpty && ids.allSatisfy { !$0.isEmpty } && Set(ids).count == ids.count
    }

    /// - Input: target ID.
    /// - Output: whether ID is in current presented suffix.
    /// - What: check exact canonical identity and hidden-prefix fence.
    /// - Dependencies: canonical IDs and prefix count.
    private func isPresented(_ id: String) -> Bool {
        canonicalIDs.dropFirst(hiddenPrefixCount).contains(id)
    }

    /// - Input: new lower boundary, optional reader anchor or explicit target.
    /// - Output: valid exact structural reveal plan or nil.
    /// - What: derive new IDs without hiding current rows; require appropriate control intent.
    /// - Dependencies: canonical ranges and owner/revision.
    private func makePlan(lower: Int, anchor: String?, target: String?) -> RevealPlan? {
        guard lower >= 0, lower < hiddenPrefixCount,
              turnRanges.contains(where: { $0.lowerBound == lower }) else { return nil }
        if let anchor {
            guard isPresented(anchor) else { return nil }
        } else if target == nil { return nil }
        if let target, !canonicalIDs[lower..<hiddenPrefixCount].contains(target) { return nil }
        return RevealPlan(owner: owner, revision: revision, insertedIDs: Array(canonicalIDs[lower..<hiddenPrefixCount]),
                          preserveVisibleAnchorID: anchor, targetID: target, newPrefixCount: lower)
    }

    private struct Candidate {
        let count: Int
        let turnRanges: [Range<Int>]
        static let all = Candidate(count: 0, turnRanges: [])
    }

    /// - Input: current canonical projected rows and independent storage-span proof.
    /// - Output: a safe contiguous suffix boundary or no trimming.
    /// - What: structural user boundaries, not successful completion. Verify
    ///   exact ordered suffix IDs and at least ten user anchors; no interior
    ///   holes, unanchored prefixes, active/protected IDs or speculative rows.
    /// - Dependencies: typed span receipt and canonical feed IDs.
    private static func safePrefix(canonical: ChatFeedSnapshot, ids: [String], exact: Bool,
                                   evidence: Evidence, initial: Bool,
                                   acceptsFreshOpening: Bool = false) -> Candidate {
        guard exact,
              evidence.exactStoredSuffixConfirmed, !evidence.searchingOrSeeking,
              !initial || evidence.confirmedBottom || (acceptsFreshOpening && evidence.permitsInitialPresentation),
              ids == evidence.canonicalDisplayIDs,
              canonical.separators.count == ids.count, canonical.messages.last?.id == canonical.lastMessageID,
              let first = canonical.messages.first, first.role == .user,
              !evidence.retainedDisplayIDs.isEmpty,
              ids.suffix(evidence.retainedDisplayIDs.count).elementsEqual(evidence.retainedDisplayIDs) else {
            return .all
        }
        let lower = ids.count - evidence.retainedDisplayIDs.count
        guard lower > 0, canonical.messages[lower].role == .user,
              canonical.messages[lower...].lazy.filter({ $0.role == .user }).count >= structuralRequestLimit,
              ids.prefix(lower).allSatisfy({ !evidence.protectedDisplayIDs.contains($0) }) else { return .all }
        let starts = canonical.messages.indices.filter { canonical.messages[$0].role == .user }
        let ends = Array(starts.dropFirst()) + [ids.count]
        return Candidate(count: lower, turnRanges: zip(starts, ends).map { $0.0..<$0.1 })
    }
}
