import Foundation
import MyCoderCore

/// An actual archived POST was rejected, not the larger raw history.
/// Builds a separately budgeted raw proposal; it never grants a POST.
@MainActor
struct OrdinaryArchivedOverflowProposal {
    typealias Recovery = OrdinaryCompactionRecovery
    typealias Policy = OrdinaryEstimatedCompactionFallback
    let rejected: Recovery.Scope
    let proposed: Recovery.Scope
    let fresh: OrdinaryArchivedCompactionGrowthPlanner.Fresh

    /// - Input: Exact captured HTTP failure from a previously accepted archive's reuse,
    ///   current raw chronology and independently known route budget.
    /// - Output: A strict raw complete-prefix extension or nil.
    /// - What: Never relabel the rejected archived body as a rejected raw POST.
    /// - Dependencies: Classifier, published growth planner, distinct physical IDs.
    static func prepare(rejected: Recovery.Scope, failure: OrdinaryDirectCompactionHook.FailureCapture,
                        archive: OrdinaryCompactionArchiveEvidence.Replacement, rawBody: Data,
                        rawLayout: Policy.Layout, capacity: Policy.Capacity, limits: Policy.Limits,
                        endpoint: Data, dialect: OrdinaryWireHistory.Dialect) -> Self? {
        let old = rejected.owner
        guard rejected.mode == .normal, rejected.routeKind == .directOpenAICompatible,
              failure.owner == old, failure.postedBody == rejected.historyRevision,
              let receipt = OrdinaryContextOverflowClassifier.classify(failure.observation, currentOwner: old)
        else { return nil }
        let rawOwner = Recovery.Owner(chatID: old.chatID, turnID: old.turnID, requestID: UUID(), attemptID: UUID(),
            routeEpochID: old.routeEpochID, providerID: old.providerID, modelID: old.modelID)
        let proposed = Recovery.Scope(mode: rejected.mode, routeKind: rejected.routeKind, owner: rawOwner,
            visitID: rejected.visitID, logicalRequestID: rejected.logicalRequestID, historyRevision: rawBody)
        let raw = Policy.Request(owner: rawOwner, encodedBody: rawBody, layout: rawLayout, limits: limits,
            budget: OrdinaryDirectCompactionBudget.evidence(owner: rawOwner, body: rawBody, capacity: capacity),
            trigger: .preflight)
        let archivedBudget = OrdinaryDirectCompactionBudget.evidence(owner: old, body: failure.postedBody, capacity: capacity)
        let decision = OrdinaryArchivedCompactionGrowthPlanner.decide(
            .init(raw: raw, archive: archive, archiveOwner: old, archiveBody: failure.postedBody,
                  archiveBudget: archivedBudget, endpoint: endpoint, dialect: dialect,
                  invocation: .archiveRejected(receipt: receipt, body: failure.postedBody)), currentOwner: old)
        guard case .fresh(let fresh) = decision, fresh.request == raw, fresh.rejectedArchiveOwner == old,
              !fresh.additionalGroupIDs.isEmpty else { return nil }
        return .init(rejected: rejected, proposed: proposed, fresh: fresh)
    }

    /// - Input: Validated successor request after one bounded summary.
    /// - Output: True only if strictly smaller than the actual rejected archive as well as the raw proposal.
    /// - What: Refuse re-dispatch of a still larger body; the reservation remains consumed.
    /// - Dependencies: Recovery exact scope and byte counts.
    func permits(_ command: Recovery.RetryCommand) -> Bool {
        command.source == proposed && command.beforeWireBytes == proposed.historyRevision.count
            && command.afterWireBytes == command.expectedBody.count
            && command.expectedBody.count < rejected.historyRevision.count
    }
}
