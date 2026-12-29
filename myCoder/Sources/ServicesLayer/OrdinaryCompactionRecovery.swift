import Foundation
import MyCoderCore

/// Ordinary-context compaction orchestration at one direct POST boundary.
/// This service owns no database, executor, provider catalog, preferences,
/// tool grants or chat view. The host supplies the exact captured snapshot
/// fence, actual transports and an atomic transient dispatch-owner advance.
@MainActor
package enum OrdinaryCompactionRecovery {
    package typealias Policy = OrdinaryEstimatedCompactionFallback
    package typealias Owner = OrdinaryContextOverflowClassifier.Owner

    package enum RouteKind: Equatable, Sendable {
        case directOpenAICompatible
        case unsupported
    }

    /// All dimensions must still match after a suspended summary or retry.
    /// visitID changes on A→B→A; historyRevision covers the full ordered owner
    /// snapshot, not an on-screen tail or the latest message timestamp.
    /// logicalRequestID stays fixed across the bounded physical successor.
    package struct Scope: Equatable, Sendable {
        package let mode: ContextMode
        package let routeKind: RouteKind
        package let owner: Owner
        package let visitID: UUID
        package let logicalRequestID: UUID
        package let historyRevision: Data

        package init(mode: ContextMode, routeKind: RouteKind, owner: Owner, visitID: UUID, logicalRequestID: UUID,
                     historyRevision: Data) {
            self.mode = mode
            self.routeKind = routeKind
            self.owner = owner
            self.visitID = visitID
            self.logicalRequestID = logicalRequestID
            self.historyRevision = historyRevision
        }

        /// - Input: a newly minted physical request/attempt owner.
        /// - Output: the identical source fence with only those physical identities advanced.
        /// - What: retain the same logical request, mode, history and visit.
        /// - Dependencies: Scope.
        func advancing(to owner: Owner) -> Scope {
            .init(mode: mode, routeKind: routeKind, owner: owner, visitID: visitID,
                  logicalRequestID: logicalRequestID, historyRevision: historyRevision)
        }
    }

    package typealias CurrentScope = @MainActor @Sendable () -> Scope?

    /// Called synchronously on the main actor after revalidating source bytes.
    /// Must compare-and-swap ONLY transient dispatch authority; it must not
    /// delete, append, edit or summarize stored chat parts.
    package typealias Advance = @MainActor @Sendable (Scope, Scope) -> Bool

    /// Summary/retry adapters must claim the permit with the actual encoded
    /// body immediately before their one physical POST. They may do owner
    /// admission checks before quota waits, but cannot reuse a claimed permit.
    package typealias SummaryDispatch = @MainActor @Sendable (
        OrdinaryCompactionSummary.Command, OrdinaryCompactionPostPermit
    ) async throws -> OrdinaryCompactionSummary.Reply
    package typealias RetryDispatch = @MainActor @Sendable (
        RetryCommand, OrdinaryCompactionPostPermit
    ) async throws -> RetryReply

    /// Host retains this object for the source logical request and its one
    /// successor. Claim before invoking the summarizer, so a cancelled,
    /// failed or rejected summary cannot trigger a second hidden compaction.
    @MainActor
    package final class AttemptBudget {
        private let source: Scope
        private var consumed: Bool

        package init(source: Scope, alreadyUsed: Bool = false) {
            self.source = source
            consumed = alreadyUsed
        }

        package var wasConsumed: Bool { consumed }

        /// - Input: the exact source scope.
        /// - Output: true at most once for that source.
        /// - What: serialize admission across concurrent/successor calls.
        /// - Dependencies: MainActor and exact Scope equality.
        func claim(_ scope: Scope) -> Bool {
            guard !consumed, scope == source else { return false }
            consumed = true
            return true
        }
    }

    package struct RetryCommand: Equatable, Sendable {
        package let source: Scope
        package let successor: Scope
        /// The only permitted new request body. It contains the immutable
        /// suffix and exactly one host-history summary data record.
        package let expectedBody: Data
        package let beforeWireBytes: Int
        package let afterWireBytes: Int
    }

    package enum RetryStatus: Equatable, Sendable {
        /// Exact successor POST accepted for the ordinary engine to continue.
        /// Not a claimed final answer or provider token-fit measurement.
        case accepted
        case rejected
        case failed
        case cancelled
    }

    package struct RetryReply: Equatable, Sendable {
        package let successor: Scope
        package let postedBody: Data
        package let status: RetryStatus

        package init(successor: Scope, postedBody: Data, status: RetryStatus) {
            self.successor = successor
            self.postedBody = postedBody
            self.status = status
        }
    }

    /// Candidate for a separate owner-scoped metadata checkpoint only after
    /// an accepted POST. Never use it to overwrite original database history.
    /// The summary is inert historical data, not a human reply or grant.
    package enum ArchiveStatus: Equatable, Sendable {
        case notRequested, committed, unconfirmed
    }

    /// The active host holds the exact reservation between callbacks.
    /// A failed reserve stops before summary; a failed accept must not cause
    /// re-dispatch of an already physically accepted successor.
    package struct JournalHooks: Sendable {
        package let reserve: @MainActor @Sendable (Policy.Request, Scope, OrdinaryCompactionSummary.Command) async throws -> Void
        package let accept: @MainActor @Sendable (Receipt, Policy.Prepared) async throws -> Void

        package init(
            reserve: @escaping @MainActor @Sendable (Policy.Request, Scope, OrdinaryCompactionSummary.Command) async throws -> Void,
            accept: @escaping @MainActor @Sendable (Receipt, Policy.Prepared) async throws -> Void
        ) {
            self.reserve = reserve
            self.accept = accept
        }
    }

    package struct Receipt: Equatable, Sendable {
        package let source: Scope
        package let successor: Scope
        package let compactedGroupIDs: [Data]
        package let preservedGroupIDs: [Data]
        package let summaryText: String
        package let beforeWireBytes: Int
        package let afterWireBytes: Int
        package let physicalAcceptance: OrdinaryCompactionPhysicalEvidence.Accepted
        package let archiveStatus: ArchiveStatus

        /// - Input: observed outcome of the separate durable checkpoint.
        /// - Output: the same accepted physical receipt with factual archive status.
        /// - What: never turn a completed physical POST into retry permission.
        /// - Dependencies: Receipt, ArchiveStatus.
        func withArchiveStatus(_ status: ArchiveStatus) -> Self {
            .init(source: source, successor: successor, compactedGroupIDs: compactedGroupIDs,
                  preservedGroupIDs: preservedGroupIDs, summaryText: summaryText,
                  beforeWireBytes: beforeWireBytes, afterWireBytes: afterWireBytes,
                  physicalAcceptance: physicalAcceptance, archiveStatus: status)
        }
    }

    package enum HoldReason: Equatable, Sendable {
        case ownerChanged
        case policy(Policy.HoldReason)
        case summaryRequestOutsideBounds
        case compactionAlreadyAttempted
        case journalReservationFailed
        case summaryFailed
        case summaryReceiptMismatch
        case summaryIncomplete
        case successorNotAdmitted
        case retryReceiptMismatch
        case successorRejected
        case successorFailed
    }

    package enum Outcome: Equatable, Sendable {
        case notApplicable
        /// Source may proceed unchanged when no compaction trigger applies.
        /// Never use this outcome for confirmed provider overflow.
        case unchanged(Policy.Advisory)
        case held(HoldReason)
        case cancelled
        case successorAccepted(Receipt)
    }

    private struct Candidate {
        let command: RetryCommand
        let plan: Policy.Plan
        let summary: String
        let prepared: Policy.Prepared
        let summaryResponse: OrdinaryCompactionPhysicalEvidence.Response
    }

    private struct SummaryObserved {
        let text: String
        let response: OrdinaryCompactionPhysicalEvidence.Response
    }

    /// - Input: exact ordinary request/fence, shared one-attempt budget,
    ///   bounded synthetic summary configuration and real dispatch adapters.
    /// - Output: unchanged, cancelled/held, or one accepted compact successor.
    /// - What: hold the full source immutable while awaiting one summary; then
    ///   prove the actual smaller replacement and send it once, only if current.
    /// - Dependencies: Policy, summary helper, exact post permit, owner advance.
    package static func run(
        request: Policy.Request, source: Scope, budget: AttemptBudget,
        summaryLimits: OrdinaryCompactionSummary.Limits,
        currentScope: @escaping CurrentScope, advance: Advance,
        summarize: @escaping SummaryDispatch, retry: RetryDispatch,
        journal: JournalHooks? = nil
    ) async -> Outcome {
        guard source.mode == .normal, source.routeKind == .directOpenAICompatible else { return .notApplicable }
        guard !Task.isCancelled, !request.isCancelled else { return .cancelled }
        guard request.owner == source.owner, !source.historyRevision.isEmpty, currentScope() == source
        else { return .held(.ownerChanged) }
        let decision = Policy.decide(request, currentOwner: source.owner)
        let plan: Policy.Plan
        switch decision {
        case .cancelled: return .cancelled
        case .sendUnchanged(let advisory): return .unchanged(advisory)
        case .hold(let reason): return .held(.policy(reason))
        case .compact(let value): plan = value
        }
        guard let summaryCommand = OrdinaryCompactionSummary.command(source: source, plan: plan, limits: summaryLimits)
        else { return .held(.summaryRequestOutsideBounds) }
        guard budget.claim(source) else { return .held(.compactionAlreadyAttempted) }
        if let journal {
            do { try await journal.reserve(request, source, summaryCommand) }
            catch { return Task.isCancelled ? .cancelled : .held(.journalReservationFailed) }
        }
        guard !Task.isCancelled, currentScope() == source else { return .held(.ownerChanged) }
        let summaryResult = await performSummary(summaryCommand, currentScope: currentScope, dispatch: summarize)
        let summary: SummaryObserved
        switch summaryResult {
        case .success(let text): summary = text
        case .failure(let outcome): return outcome
        }
        guard !Task.isCancelled else { return .cancelled }
        guard currentScope() == source else { return .held(.ownerChanged) }
        let candidateResult = prepareCandidate(source: source, plan: plan, summary: summary)
        let candidate: Candidate
        switch candidateResult {
        case .success(let value): candidate = value
        case .failure(let outcome): return outcome
        }
        let outcome = await performSuccessor(candidate, currentScope: currentScope, advance: advance, dispatch: retry)
        guard let journal, case .successorAccepted(let receipt) = outcome else { return outcome }
        do {
            try await journal.accept(receipt, candidate.prepared)
            return .successorAccepted(receipt.withArchiveStatus(.committed))
        } catch {
            // The provider already accepted this physical successor. A
            // missing durable checkpoint is explicit, never another POST.
            return .successorAccepted(receipt.withArchiveStatus(.unconfirmed))
        }
    }

    private enum Step<Value> {
        case success(Value)
        case failure(Outcome)
    }

    /// - Input: synthetic host command, current fence and summary callback.
    /// - Output: validated nonempty summary text or a typed failure.
    /// - What: use the existing ConversationSummarizer abstraction exactly
    ///   once on complete prefix data, never its legacy lossy feed selector.
    /// - Dependencies: summary helper and one-POST permit.
    private static func performSummary(
        _ command: OrdinaryCompactionSummary.Command, currentScope: @escaping CurrentScope,
        dispatch: @escaping SummaryDispatch
    ) async -> Step<SummaryObserved> {
        let permit = OrdinaryCompactionPostPermit(scope: command.source, expectedBody: command.expectedBody,
            currentScope: currentScope, kind: .summary, commandID: command.commandID)
        defer { permit.revoke() }
        let summarizer = ConversationSummarizer(transport: { prompt in
            try await OrdinaryCompactionSummary.consume(prompt, command: command, permit: permit, dispatch: dispatch)
        })
        do {
            try Task.checkCancellation()
            // The data prompt consists of the full selected canonical array.
            // Do NOT call summarize(messages:maxTokens:): it clips older rows.
            let raw = try await summarizer.ordinaryHostSummary(dataPrompt: command.dataPrompt)
            try permit.authorize()
            guard permit.wasClaimed, let response = permit.physicalResponse
            else { return .failure(.held(.summaryReceiptMismatch)) }
            return .success(.init(text: raw, response: response))
        } catch is CancellationError {
            return .failure(.cancelled)
        } catch {
            guard !Task.isCancelled else { return .failure(.cancelled) }
            guard currentScope() == command.source else { return .failure(.held(.ownerChanged)) }
            if let failure = error as? OrdinaryCompactionSummary.SummaryFailure {
                switch failure {
                case .receiptMismatch: return .failure(.held(.summaryReceiptMismatch))
                case .incomplete: return .failure(.held(.summaryIncomplete))
                }
            }
            if error is OrdinaryCompactionPostPermit.PermitFailure {
                return .failure(.held(.summaryReceiptMismatch))
            }
            return .failure(.held(.summaryFailed))
        }
    }

    /// - Input: validated source plan and nonempty summary text.
    /// - Output: exact candidate bytes bound to one fresh physical successor.
    /// - What: request no new tools/settings; verify strictly smaller wire
    ///   without claiming measured token fit or any physical send.
    /// - Dependencies: Policy and same-lineage Owner.
    private static func prepareCandidate(source: Scope, plan: Policy.Plan, summary: SummaryObserved) -> Step<Candidate> {
        guard let body = Policy.replacementBody(for: plan, summaryText: summary.text) else {
            return .failure(.held(.policy(.invalidOrOversizedSummary)))
        }
        let old = source.owner
        let next = Owner(chatID: old.chatID, turnID: old.turnID, requestID: UUID(), attemptID: UUID(),
                         routeEpochID: old.routeEpochID, providerID: old.providerID, modelID: old.modelID)
        let destination = source.advancing(to: next)
        let prepared = Policy.Prepared(sourceOwner: old, newOwner: next, compactedGroupIDs: plan.compactedGroupIDs,
            preservedGroupIDs: plan.preservedGroupIDs, summaryText: summary.text, encodedBody: body, compactionsUsed: 1)
        // Candidate validation against the proposed identity is not admission.
        // The live CAS and physical post permit must still succeed below.
        let verdict = Policy.validatePrepared(prepared, against: plan, currentOwner: next)
        switch verdict {
        case .cancelled: return .failure(.cancelled)
        case .hold(let reason): return .failure(.held(.policy(reason)))
        case .retryWithUnverifiedTokenFit(let before, let after):
            let command = RetryCommand(source: source, successor: destination, expectedBody: body,
                                       beforeWireBytes: before, afterWireBytes: after)
            return .success(Candidate(command: command, plan: plan, summary: summary.text,
                                      prepared: prepared, summaryResponse: summary.response))
        }
    }

    /// - Input: candidate proven smaller, current fence, transient CAS and retry callback.
    /// - Output: exact accepted successor receipt or a typed failure; no implicit second send.
    /// - What: advance authority once, enforce exact body claim, refuse stale
    ///   reply/owner/bytes. The caller's ordinary engine consumes accepted output.
    /// - Dependencies: owner fence, SinglePostPermit, typed RetryReply.
    private static func performSuccessor(_ candidate: Candidate, currentScope: @escaping CurrentScope,
                                         advance: Advance, dispatch: RetryDispatch) async -> Outcome {
        let command = candidate.command
        guard !Task.isCancelled else { return .cancelled }
        guard currentScope() == command.source else { return .held(.ownerChanged) }
        guard advance(command.source, command.successor), currentScope() == command.successor
        else { return .held(.successorNotAdmitted) }
        let permit = OrdinaryCompactionPostPermit(scope: command.successor, expectedBody: command.expectedBody,
            currentScope: currentScope, kind: .successor, commandID: command.successor.owner.requestID)
        defer { permit.revoke() }
        do {
            try permit.authorize()
            let reply = try await dispatch(command, permit)
            try permit.authorize()
            guard permit.wasClaimed, reply.successor == command.successor, reply.postedBody == command.expectedBody
            else { return .held(.retryReceiptMismatch) }
            switch reply.status {
            case .cancelled: return .cancelled
            case .rejected: return .held(.successorRejected)
            case .failed: return .held(.successorFailed)
            case .accepted:
                guard let successorResponse = permit.physicalResponse,
                      let physical = OrdinaryCompactionPhysicalEvidence.acceptedAfterVerifiedResponses(
                          summary: candidate.summaryResponse, successor: successorResponse, summaryText: candidate.summary)
                else { return .held(.retryReceiptMismatch) }
                return .successorAccepted(.init(source: command.source, successor: command.successor,
                    compactedGroupIDs: candidate.plan.compactedGroupIDs, preservedGroupIDs: candidate.plan.preservedGroupIDs,
                    summaryText: candidate.summary, beforeWireBytes: command.beforeWireBytes,
                    afterWireBytes: command.afterWireBytes, physicalAcceptance: physical, archiveStatus: .notRequested))
            }
        } catch is CancellationError {
            return .cancelled
        } catch {
            guard !Task.isCancelled else { return .cancelled }
            guard currentScope() == command.successor else { return .held(.ownerChanged) }
            if error is OrdinaryCompactionPostPermit.PermitFailure { return .held(.retryReceiptMismatch) }
            return .held(.successorFailed)
        }
    }
}
