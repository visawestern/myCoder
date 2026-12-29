import Foundation
import MyCoderCore

/// Additive actual ordinary-direct transport hook. The caller supplies the
/// actual installed full-history/recovery admission, owner snapshot and raw
/// physical failure capture (before any host-decorated error string).
/// Only the legacy outcome may run the old generic history-trim policy.
@MainActor
package enum OrdinaryDirectCompactionHook {
    package typealias Recovery = OrdinaryCompactionRecovery
    package typealias Policy = OrdinaryEstimatedCompactionFallback
    package typealias Classifier = OrdinaryContextOverflowClassifier

    package struct FailureCapture: Equatable, Sendable {
        package let owner: Classifier.Owner
        package let postedBody: Data
        package let observation: Classifier.Observation

        package init(owner: Classifier.Owner, postedBody: Data, observation: Classifier.Observation) {
            self.owner = owner
            self.postedBody = postedBody
            self.observation = observation
        }
    }

    package enum Invocation: Equatable, Sendable {
        case beforePost
        case failedPost(FailureCapture)
    }

    package struct Input: Equatable, Sendable {
        package let admission: OrdinaryCompactionLegacyGate.Admission?
        package let source: Recovery.Scope
        /// Actual canonical body built for the captured owner, before/after
        /// physical dispatch as indicated by invocation.
        package let body: Data
        package let layout: Policy.Layout
        package let limits: Policy.Limits
        package let budget: Policy.BudgetEvidence
        package let invocation: Invocation
        package let compactionsUsed: Int

        package init(admission: OrdinaryCompactionLegacyGate.Admission?, source: Recovery.Scope,
                     body: Data, layout: Policy.Layout, limits: Policy.Limits,
                     budget: Policy.BudgetEvidence = .unknown, invocation: Invocation,
                     compactionsUsed: Int) {
            self.admission = admission
            self.source = source
            self.body = body
            self.layout = layout
            self.limits = limits
            self.budget = budget
            self.invocation = invocation
            self.compactionsUsed = compactionsUsed
        }
    }

    package enum HoldReason: Equatable, Sendable {
        case staleRouteOrSnapshot
        case stalePhysicalRequest
    }

    package enum Outcome: Equatable, Sendable {
        /// The only outcome for which existing generic compaction/rotation
        /// logic remains eligible. All other outcomes explicitly forbid
        /// falling through to arbitrary history deletion.
        case legacyHandling
        /// No positively classified context rejection. Retain exact ordinary
        /// history; a separate transport/output policy may handle the error
        /// but must never use ContextOverflowTrimLogic or drop old messages.
        case preserveOrdinaryHistory
        case recovery(Recovery.Outcome)
        case held(HoldReason)
        case cancelled

        package var allowsLegacyHistoryTrim: Bool { self == .legacyHandling }
    }

    /// - Input: captured ordinary boundary, actual raw observation if failed,
    ///   one logical attempt budget and exact summary/retry host adapters.
    /// - Output: legacy, preserve full ordinary input, fenced recovery, or hold.
    /// - What: do not use substring/error text or generic oversized classification;
    ///   only matching structured current error or safe preflight enters recovery.
    /// - Dependencies: installed gate, exact classifier, Recovery single-post permits.
    package static func handle(
        _ input: Input, attemptBudget: Recovery.AttemptBudget, summaryLimits: OrdinaryCompactionSummary.Limits,
        currentScope: @escaping Recovery.CurrentScope, advance: Recovery.Advance,
        summarize: @escaping Recovery.SummaryDispatch, retry: Recovery.RetryDispatch,
        journal: Recovery.JournalHooks? = nil
    ) async -> Outcome {
        switch OrdinaryCompactionLegacyGate.disposition(input.admission) {
        case .legacyHandling: return .legacyHandling
        case .staleOrdinaryAdmission: return .held(.staleRouteOrSnapshot)
        case .boundedOrdinaryRecovery: break
        }
        guard !Task.isCancelled else { return .cancelled }
        guard let admission = input.admission, admission.captured.matches(input.source),
              currentScope() == input.source else { return .held(.staleRouteOrSnapshot) }
        let trigger: Policy.Trigger
        switch input.invocation {
        case .beforePost:
            trigger = .preflight
        case .failedPost(let failure):
            guard failure.owner == input.source.owner, failure.postedBody == input.body else {
                return .held(.stalePhysicalRequest)
            }
            if case .httpResponse(let response) = failure.observation, response.owner != failure.owner {
                return .held(.stalePhysicalRequest)
            }
            guard let receipt = Classifier.classify(failure.observation, currentOwner: failure.owner)
            else { return .preserveOrdinaryHistory }
            trigger = .providerOverflow(receipt: receipt, rejectedBody: failure.postedBody)
        }
        let request = Policy.Request(owner: input.source.owner, encodedBody: input.body, layout: input.layout,
            limits: input.limits, budget: input.budget, trigger: trigger, compactionsUsed: input.compactionsUsed)
        return .recovery(await Recovery.run(request: request, source: input.source, budget: attemptBudget,
            summaryLimits: summaryLimits, currentScope: currentScope, advance: advance,
            summarize: summarize, retry: retry, journal: journal))
    }
}
