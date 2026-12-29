import Foundation

/// Pure later-turn planning for an already owner-validated durable archive.
/// Reusing an accepted checkpoint is not provider fit, a physical POST, or a
/// fresh summary. The UI/transport must authorize current scope and bind any
/// returned raw candidate separately before starting Recovery.
package enum OrdinaryArchivedCompactionGrowthPlanner {
    package typealias Policy = OrdinaryEstimatedCompactionFallback
    package typealias Archive = OrdinaryCompactionArchiveEvidence
    package typealias Owner = OrdinaryContextOverflowClassifier.Owner

    package enum Invocation: Equatable, Sendable {
        /// Choose raw or exact archived body before either can be dispatched.
        case beforePost
        /// Only an actual matching typed rejection of the *archived* body.
        /// This receipt must never be attached to the larger raw body.
        case archiveRejected(receipt: Policy.OverflowReceipt, body: Data)
    }

    package struct Input: Equatable, Sendable {
        /// Exact raw complete chronological projection. The trigger must be
        /// preflight; a fresh proposal is not falsely claimed as already rejected.
        package let raw: Policy.Request
        package let archive: Archive.Replacement
        package let archiveOwner: Owner
        /// Exact storage-validated reapplication body, independently recomputed.
        package let archiveBody: Data
        package let archiveBudget: Policy.BudgetEvidence
        package let endpoint: Data
        package let dialect: OrdinaryWireHistory.Dialect
        package let invocation: Invocation

        package init(raw: Policy.Request, archive: Archive.Replacement, archiveOwner: Owner,
                     archiveBody: Data, archiveBudget: Policy.BudgetEvidence, endpoint: Data,
                     dialect: OrdinaryWireHistory.Dialect, invocation: Invocation) {
            self.raw = raw
            self.archive = archive
            self.archiveOwner = archiveOwner
            self.archiveBody = archiveBody
            self.archiveBudget = archiveBudget
            self.endpoint = endpoint
            self.dialect = dialect
            self.invocation = invocation
        }
    }

    package struct Reuse: Equatable, Sendable {
        package let owner: Owner
        package let body: Data
        package let layout: Policy.Layout
        /// This is always an approximate/unknown advisory, never fit evidence.
        package let advisory: Policy.Advisory
    }

    package struct Fresh: Equatable, Sendable {
        /// Complete original raw body and exact independent preflight evidence.
        /// Host must reserve one summary and bind this before any physical POST.
        package let request: Policy.Request
        package let plan: Policy.Plan
        package let previousGroupIDs: [Data]
        package let additionalGroupIDs: [Data]
        /// Non-nil when switching from an actually rejected archive's physical
        /// identity to a fresh raw *proposal*. This is not a granted CAS.
        package let rejectedArchiveOwner: Owner?
    }

    package enum HoldReason: Equatable, Sendable {
        case invalidOwner
        case notRawPreflight
        case staleArchiveRejection
        case compactionAlreadyUsed
        case rejectedArchiveNeedsExtendedRawPlan
    }

    package enum Decision: Equatable, Sendable {
        /// No archive projection was confirmed; hand off to the existing exact
        /// raw ordinary policy. This is not permission to trim or send directly.
        case useRawPolicy
        case reuse(Reuse)
        case fresh(Fresh)
        case hold(HoldReason)
        case cancelled
    }

    /// - Input: live owner, complete raw candidate and verified archive proposal.
    /// - Output: reuse, one independently justified extended raw preflight plan,
    ///   ordinary raw handling, or honest hold/cancellation.
    /// - What: only extend strictly beyond already summarized old groups;
    ///   never treat an archive rejection as actual rejection of the raw body.
    /// - Dependencies: exact Archive.reapply, Policy.decide and owner lineage.
    package static func decide(_ input: Input, currentOwner: Owner) -> Decision {
        if input.raw.isCancelled { return .cancelled }
        guard case .preflight = input.raw.trigger else { return .hold(.notRawPreflight) }
        guard currentOwner == input.archiveOwner,
              sameLineage(input.raw.owner, input.archiveOwner) else { return .hold(.invalidOwner) }
        let rejection: Owner?
        switch input.invocation {
        case .beforePost:
            guard input.raw.owner == input.archiveOwner else { return .hold(.invalidOwner) }
            rejection = nil
        case .archiveRejected(let receipt, let rejectedBody):
            guard receipt.owner == input.archiveOwner, rejectedBody == input.archiveBody,
                  input.raw.owner.requestID != input.archiveOwner.requestID,
                  input.raw.owner.attemptID != input.archiveOwner.attemptID else { return .hold(.staleArchiveRejection) }
            rejection = input.archiveOwner
        }
        guard let projection = verifiedReuse(input) else {
            return rejection == nil ? .useRawPolicy : .hold(.staleArchiveRejection)
        }
        if input.raw.compactionsUsed != 0 {
            return rejection == nil ? .reuse(projection) : .hold(.compactionAlreadyUsed)
        }
        // Unknown/below archived estimates are not a reason to re-summarize
        // the same complete work. A proven rejection is a separate trigger.
        if rejection == nil, !near(projection.advisory) { return .reuse(projection) }
        guard let extensionPlan = largerRawPlan(input, projection: projection, rejection: rejection) else {
            return rejection == nil ? .reuse(projection) : .hold(.rejectedArchiveNeedsExtendedRawPlan)
        }
        return .fresh(extensionPlan)
    }

    /// - Input: source-owned archive, exact raw opening and actual physical proposal.
    /// - Output: immutable smaller reapplication with correctly mapped layout/advisory.
    /// - What: recompute bytes instead of trusting persisted or caller flags.
    /// - Dependencies: Archive.reapply and actual encoded-body budget verification.
    private static func verifiedReuse(_ input: Input) -> Reuse? {
        guard let body = Archive.reapply(input.archive, owner: input.archiveOwner, endpoint: input.endpoint,
            dialect: input.dialect, body: input.raw.encodedBody, layout: input.raw.layout),
              body == input.archiveBody else { return nil }
        let groups = input.archive.source.groups
        let raw = input.raw.layout
        // The archived frame is fixed leading historical data, not a current
        // human turn or a second eligible group.
        let layout = Policy.Layout(leadingMessageCount: raw.leadingMessageCount + 1,
            priorGroups: Array(raw.priorGroups.dropFirst(groups.count)),
            trailingMessageCount: raw.trailingMessageCount, retainLatestGroups: raw.retainLatestGroups)
        let candidate = Policy.Request(owner: input.archiveOwner, encodedBody: body, layout: layout,
            limits: input.raw.limits, budget: input.archiveBudget, compactionsUsed: input.raw.compactionsUsed)
        let advisory: Policy.Advisory
        switch Policy.decide(candidate, currentOwner: input.archiveOwner) {
        case .sendUnchanged(let value): advisory = value
        case .compact(let prospective): advisory = prospective.advisory
        case .hold, .cancelled: return nil
        }
        return .init(owner: input.archiveOwner, body: body, layout: layout, advisory: advisory)
    }

    /// - Input: exact raw proposal, verified reuse and optional prior rejection identity.
    /// - Output: genuinely extended raw preflight plan or nil.
    /// - What: use only independently bound known raw evidence; before first
    ///   POST both raw and reused estimates must agree on capacity/reserve.
    /// - Dependencies: Policy.decide, strict old group prefix and matching budget.
    private static func largerRawPlan(_ input: Input, projection: Reuse, rejection: Owner?) -> Fresh? {
        guard case .conservativeEstimate(let raw) = input.raw.budget else { return nil }
        if case .conservativeEstimate(let archived) = input.archiveBudget {
            guard raw.capacity == archived.capacity, raw.outputReserve == archived.outputReserve,
                  archived.owner == input.archiveOwner, archived.encodedBody == projection.body else { return nil }
        } else if rejection == nil { return nil }
        // In the post-rejection case, raw.owner is a proposed fresh scope.
        // This call plans against it; the host must CAS current rejected scope
        // to that proposal before reserve/summary dispatch.
        guard case .compact(let plan) = Policy.decide(input.raw, currentOwner: input.raw.owner),
              near(plan.advisory) else { return nil }
        let old = input.archive.source.groups.map(\.id)
        let selected = plan.compactedGroupIDs
        guard selected.count > old.count, Array(selected.prefix(old.count)) == old else { return nil }
        return .init(request: input.raw, plan: plan, previousGroupIDs: old,
            additionalGroupIDs: Array(selected.dropFirst(old.count)), rejectedArchiveOwner: rejection)
    }

    /// - Input: policy advisory of this exact body.
    /// - Output: true only for a known, buffered near-capacity estimate.
    /// - What: never infer measured token fit or trigger from unknown.
    /// - Dependencies: Policy.Advisory.
    private static func near(_ advisory: Policy.Advisory) -> Bool {
        if case .conservativeEstimate(_, _, let nearOrOver) = advisory { return nearOrOver }
        return false
    }

    /// - Input: old rejected/proposed archive identity and raw proposal.
    /// - Output: exact route/chat/turn equality without requiring same physical IDs.
    /// - What: protect foreign route or other user turn; fresh physical IDs separately checked.
    /// - Dependencies: byte-exact Owner fields.
    private static func sameLineage(_ a: Owner, _ b: Owner) -> Bool {
        a.hasIdentity && b.hasIdentity && a.chatID == b.chatID && a.turnID == b.turnID
            && a.routeEpochID == b.routeEpochID && a.providerID == b.providerID && a.modelID == b.modelID
    }
}
