import Foundation

/// One passive display's conservative idle deadline. No message payloads,
/// storage, native views, task, or global singleton. The real caller must
/// prove current local native visibility and group membership before sampling.
/// All instants come from the caller's monotonic clock, never wall time.
package struct PassiveStructuralIdleDeadline {
    package struct Visit: Equatable, Sendable {
        package let owner: ChatTurnDisplayPolicy.Owner
        package let projectRoot: String
        package let sourceRevision: UUID
        package let attachmentID: UUID

        package init(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String,
                     sourceRevision: UUID, attachmentID: UUID) {
            self.owner = owner
            self.projectRoot = projectRoot
            self.sourceRevision = sourceRevision
            self.attachmentID = attachmentID
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.owner == rhs.owner
                && lhs.owner.chatID.utf8.elementsEqual(rhs.owner.chatID.utf8)
                && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
                && lhs.sourceRevision == rhs.sourceRevision
                && lhs.attachmentID == rhs.attachmentID
        }
    }

    package struct Publication: Equatable, Sendable {
        package let visit: Visit
        package let presentationRevision: UUID
        package let interactionID: UUID
        package let presentedIDs: [String]

        package init(visit: Visit, presentationRevision: UUID,
                     interactionID: UUID, presentedIDs: [String]) {
            self.visit = visit
            self.presentationRevision = presentationRevision
            self.interactionID = interactionID
            self.presentedIDs = presentedIDs
        }

        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.visit == rhs.visit
                && lhs.presentationRevision == rhs.presentationRevision
                && lhs.interactionID == rhs.interactionID
                && lhs.presentedIDs.count == rhs.presentedIDs.count
                && zip(lhs.presentedIDs, rhs.presentedIDs).allSatisfy {
                    $0.0.utf8.elementsEqual($0.1.utf8)
                }
        }
    }

    package struct Ticket: Equatable, Sendable {
        package let id: UUID
        package let publication: Publication
        package let groupIDs: Set<String>
        package let due: ContinuousClock.Instant
    }

    private var visit: Visit?
    private var encountered: Set<String> = []
    private var pending: Ticket?
    private var claimed: Ticket?

    package init() {}

    /// - Input: exact live visit and earlier group anchors intersecting the real viewport.
    /// - Output: observed group anchors for this visit only.
    /// - What: record evidence of an encountered group, not a claim all of its rows were read.
    ///   Call only with positively observed groups, never the entire newly exposed prefix.
    /// - Dependencies: visit fence and caller's canonical group mapping.
    package mutating func noteEncounter(visit next: Visit, observedGroupIDs: Set<String>) {
        if visit != next {
            invalidate()
            visit = next
        }
        let oldCount = encountered.count
        encountered.formUnion(observedGroupIDs)
        if encountered.count != oldCount { cancelIdle() }
    }

    /// - Input: exact acknowledged publication, currently eligible group anchors and actual
    ///   native bottom, with an injected monotonic instant.
    /// - Output: one unchanged or fresh 300-second deadline; nil when unqualified.
    /// - What: only encountered, still-present and currently eligible groups qualify.
    ///   A repeated identical bottom receipt never extends an existing deadline.
    /// - Dependencies: positive caller-proved native geometry and current protection facts.
    package mutating func beginIdle(
        publication: Publication, eligibleGroupIDs: Set<String>,
        isAtPhysicalBottom: Bool, now: ContinuousClock.Instant
    ) -> Ticket? {
        guard visit == publication.visit else {
            invalidate()
            return nil
        }
        guard isAtPhysicalBottom else {
            cancelIdle()
            return nil
        }
        let groups = authorizedGroups(publication: publication, eligibleGroupIDs: eligibleGroupIDs)
        guard !groups.isEmpty else {
            cancelIdle()
            return nil
        }
        if let claimed, claimed.publication == publication, claimed.groupIDs == groups {
            return nil
        }
        if let pending, pending.publication == publication, pending.groupIDs == groups {
            return pending
        }
        claimed = nil
        let next = Ticket(id: UUID(), publication: publication, groupIDs: groups,
                          due: now.advanced(by: ChatTurnDisplayPolicy.renderedCacheIdleInterval))
        pending = next
        return next
    }

    /// - Input: actual reader motion/input or another interruption in this same visit.
    /// - Output: no pending or claimed deadline; encountered groups remain.
    /// - What: invalidate an asynchronous claim immediately without discarding valid
    ///   same-source encounter facts; later true-bottom return starts a new full interval.
    /// - Dependencies: pending and claimed identities.
    package mutating func cancelIdle() {
        pending = nil
        claimed = nil
    }

    /// - Input: unknown geometry, source, owner or native attachment change.
    /// - Output: empty visit and encounter/deadline state.
    /// - What: fail closed across remounts and stale source generations.
    /// - Dependencies: local visit and deadline state.
    package mutating func invalidate() {
        cancelIdle()
        visit = nil
        encountered.removeAll()
    }

    /// - Input: the pending ticket and a newly verified exact current publication/eligibility.
    /// - Output: once, the observed group anchors eligible to request a fresh typed stored span.
    /// - What: require all 300 seconds and current native bottom; reject stale callbacks.
    ///   This is permission to verify a candidate, never permission to hide or purge rows.
    /// - Dependencies: injected monotonic clock and current caller-proved facts.
    package mutating func take(
        ticket: Ticket, publication: Publication, eligibleGroupIDs: Set<String>,
        isAtPhysicalBottom: Bool, now: ContinuousClock.Instant
    ) -> Set<String>? {
        guard pending == ticket else { return nil }
        guard matches(ticket, publication: publication, eligibleGroupIDs: eligibleGroupIDs,
                      isAtPhysicalBottom: isAtPhysicalBottom) else {
            cancelIdle()
            return nil
        }
        guard now >= ticket.due else { return nil }
        pending = nil
        claimed = ticket
        return ticket.groupIDs
    }

    /// - Input: a previously consumed ticket and fresh current facts after asynchronous read.
    /// - Output: true while this exact one-shot claim still belongs to the current reader.
    /// - What: reject stale results after any cancellation or publication/protection change.
    ///   The caller still needs the exact typed span and provisional native trim acknowledgement.
    /// - Dependencies: claimed ticket and current native/structural evidence.
    package func isClaimCurrent(
        ticket: Ticket, publication: Publication, eligibleGroupIDs: Set<String>,
        isAtPhysicalBottom: Bool
    ) -> Bool {
        claimed == ticket && matches(ticket, publication: publication,
                                    eligibleGroupIDs: eligibleGroupIDs,
                                    isAtPhysicalBottom: isAtPhysicalBottom)
    }

    /// - Input: ticket and freshly revalidated read/viewport facts.
    /// - Output: exact current one-shot authority.
    /// - What: compare full publication and currently authorized group set, not just time.
    /// - Dependencies: visit, exact row identities and encounter intersection.
    private func matches(_ ticket: Ticket, publication: Publication,
                         eligibleGroupIDs: Set<String>, isAtPhysicalBottom: Bool) -> Bool {
        visit == publication.visit
            && ticket.publication == publication
            && isAtPhysicalBottom
            && ticket.groupIDs == authorizedGroups(publication: publication,
                                                   eligibleGroupIDs: eligibleGroupIDs)
    }

    /// - Input: current publication and eligible structural group anchors.
    /// - Output: observed group anchors still present and eligible.
    /// - What: exclude unknown/unobserved or unmounted groups before creating a deadline.
    /// - Dependencies: encountered IDs and current presented row IDs.
    private func authorizedGroups(publication: Publication, eligibleGroupIDs: Set<String>) -> Set<String> {
        guard !publication.visit.owner.chatID.isEmpty,
              !publication.presentedIDs.isEmpty,
              publication.presentedIDs.count <= 250,
              Set(publication.presentedIDs).count == publication.presentedIDs.count else { return [] }
        return encountered.intersection(eligibleGroupIDs).intersection(publication.presentedIDs)
    }
}
