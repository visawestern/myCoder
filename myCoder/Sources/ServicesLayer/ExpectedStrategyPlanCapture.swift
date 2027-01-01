import Foundation
import MyCoderCore
import MyCoderStorage

/// Local capture for one owned strategy comparison. Capture the saved plan
/// before search, then carry separately checked worker+verifier terminal evidence.
/// Neither external text nor the model gets a plan write or acceptance handle.
@MainActor
final class ExpectedStrategyPlanCapture {
    enum Phase: Sendable { case worker, verifier }
    enum Settlement {
        case noProposal, proposed, accepted(StrategyPlanAcceptanceReceipt)
    }
    typealias Outcome = (childID: String, text: String, failed: Bool)
    private let database: DatabaseBridge
    private let base: StrategyPlanBaseReceipt
    private let owner: ExpectedTaskChildOwner
    private let originalClaim: UUID?
    private let originalAcceptanceAuthorization: DirectRequestDispatch.Authorization?
    private var workerEvidence: ExpectedTaskTerminalEvidence?
    private var verifierEvidence: ExpectedTaskTerminalEvidence?
    private var invalid = false
    private var consumed = false
    private var requestedTypedReview = false

    private init(database: DatabaseBridge, base: StrategyPlanBaseReceipt, owner: ExpectedTaskChildOwner,
                 originalClaim: UUID?, originalAcceptanceAuthorization: DirectRequestDispatch.Authorization?) {
        self.database = database
        self.base = base
        self.owner = owner
        self.originalClaim = originalClaim
        self.originalAcceptanceAuthorization = originalAcceptanceAuthorization
    }

    /// - Input: actual admitted running task, explicit original context and task Store.
    /// - Output: pre-search existing decomposed plan receipt, or no plan capture.
    /// - What: never create a new plan or borrow a visible project's revision.
    /// - Dependencies: exact saved parent and existing read-only graph capture.
    static func prepare(task: ExpectedTask, context: SubagentRunner.Context,
                        store: ExpectedTaskStore, originalAssessmentClaim: UUID?,
                        originalAcceptanceAuthorization: DirectRequestDispatch.Authorization?) -> ExpectedStrategyPlanCapture? {
        guard OrchestratorWorkOrder.challengesApproach(task.text), task.status == .runningParallel,
              context.capturedGuidance == nil, context.workingRoot == nil,
              context.expectedTaskTerminalEvidenceSink == nil,
              let owner = context.expectedTaskChildOwner, let database = context.requestDatabase,
              store.ownsDatabase(database), !context.projectRoot.isEmpty,
              context.projectRoot.utf8.elementsEqual(owner.scope.owner.storedDirectory.utf8)
        else { return nil }
        do {
            // The admitted direct composer command is consumed once, never reconstructed from the task text.
            var consent: OriginalStrategyReplanConsent?
            if let claim = originalAssessmentClaim, originalAcceptanceAuthorization != nil,
               store.ownsAssessment(task.id, claim: claim) {
                consent = store.originalStrategyReplans.consume(task: task, owner: owner, database: database)
            }
            let base = try database.db.captureStrategyPlanBase(owner: owner, task: task, originalConsent: consent?.witness)
            return .init(database: database, base: base, owner: owner,
                originalClaim: consent == nil ? nil : originalAssessmentClaim,
                originalAcceptanceAuthorization: consent == nil ? nil : originalAcceptanceAuthorization)
        } catch {
            // Absent, stale or unsupported saved plans do not prohibit a comparison.
            return nil
        }
    }

    /// - Input: same worker route and one host-controlled phase.
    /// - Output: a context with a private one-use terminal evidence callback.
    /// - What: worker and verifier stay distinct; no model-provided receipt or authority.
    /// - Dependencies: actual checked child runner and local capture.
    func capturing(_ context: SubagentRunner.Context, phase: Phase) -> SubagentRunner.Context {
        var copy = context
        copy.expectedTaskTerminalEvidenceSink = { [weak self] evidence in
            self?.record(evidence, phase: phase)
        }
        return copy
    }

    /// - Input: opaque child terminal evidence and exact host phase.
    /// - Output: one retained receipt for its phase; duplicates withhold the pair.
    /// - What: never replace the first physical worker/verifier with a later result.
    /// - Dependencies: checked child evidence sink.
    private func record(_ evidence: ExpectedTaskTerminalEvidence, phase: Phase) {
        guard !consumed, !invalid else { return }
        switch phase {
        case .worker:
            guard workerEvidence == nil else {
                invalid = true
                return
            }
            workerEvidence = evidence
        case .verifier:
            guard verifierEvidence == nil else {
                invalid = true
                return
            }
            verifierEvidence = evidence
        }
    }

    /// - Input: actual worker outcome, its retained terminal evidence, and the parent child slot.
    /// - Output: true only for exact final response text and exact child identity.
    /// - What: stitched/mismatched text is not a physical last-reply receipt.
    /// - Dependencies: immutable checked terminal evidence.
    private func matches(_ evidence: ExpectedTaskTerminalEvidence, outcome: Outcome, childID: String?) -> Bool {
        !outcome.failed && evidence.childID.utf8.elementsEqual(outcome.childID.utf8)
            && childID?.utf8.elementsEqual(evidence.childID.utf8) == true
            && evidence.text.utf8.elementsEqual(outcome.text.utf8)
    }

    /// - Input: original worker assignment.
    /// - Output: optional exact bounded saved-plan review context, no mutation authorization.
    /// - What: only an actual pre-search graph permits requesting a typed change.
    /// - Dependencies: captured immutable review context.
    func workerPrompt(_ original: String) -> String {
        guard let review = base.reviewContext else { return original }
        do {
            let prompt = try StrategyPlanTypedCandidate.workerPrompt(original, review: review)
            requestedTypedReview = true
            return prompt
        } catch {
            return original
        }
    }

    /// - Input: actual returned worker report and committed verifying parent.
    /// - Output: absent, invalid, or exact admitted typed candidate.
    /// - What: validate against the same pre-search graph and source child before the verifier gets its assignment.
    /// - Dependencies: actual terminal receipt, strict parser and read-only current graph check.
    func candidate(from outcome: Outcome, task: ExpectedTask) -> StrategyPlanCandidateAttempt {
        guard requestedTypedReview, outcome.text.contains(StrategyPlanTypedCandidate.marker) else { return .none }
        guard let workerEvidence, matches(workerEvidence, outcome: outcome, childID: task.childSessionID),
              let candidate = StrategyPlanTypedCandidate.parse(outcome.text)
        else { return .invalid }
        do {
            try database.db.validateStrategyPlanChangeForReview(base: base, change: candidate.change)
            return .valid(candidate)
        } catch {
            return .invalid
        }
    }

    /// - Input: original independent check and this exact attempted candidate.
    /// - Output: verifier-specific context with the same saved plan data, not worker JSON-generation commands.
    /// - What: the verifier must assess rather than produce the candidate.
    /// - Dependencies: captured bounded review data and exact candidate proof.
    func verificationPrompt(_ original: String, candidate: StrategyPlanCandidateAttempt) -> String {
        guard requestedTypedReview, let review = base.reviewContext else {
            return candidate.verifierPrompt(original)
        }
        do {
            let context = original + "\n\n" + (try StrategyPlanTypedCandidate.reviewData(review))
            return candidate.verifierPrompt(context)
        } catch {
            return candidate.verifierPrompt(original)
        }
    }

    /// - Input: actual parent done image and separately captured physical worker/verifier returns.
    /// - Output: no proposal, durable review-only proposal, or explicitly authorized accepted graph receipt.
    /// - What: independent exact typed verification plus a separate original composer capture are required to apply.
    /// - Dependencies: owner-bound Storage transaction, independent verification and exact saved replies.
    func recordIfVerified(task: ExpectedTask, worker: Outcome, verifier: Outcome,
                          candidate: StrategyPlanCandidateAttempt, store: ExpectedTaskStore) -> Settlement {
        guard !consumed else { return .noProposal }
        consumed = true
        guard !invalid, task.status == .done, task.id == owner.taskID,
              ExpectedTaskVerificationLogic.verdict(from: verifier.text, strategy: true) == .pass,
              let workerEvidence, let verifierEvidence,
              !workerEvidence.childID.utf8.elementsEqual(verifierEvidence.childID.utf8),
              matches(workerEvidence, outcome: worker, childID: task.childSessionID),
              matches(verifierEvidence, outcome: verifier, childID: task.verifySessionID)
        else { return .noProposal }
        do {
            _ = try database.db.recordVerifiedStrategyPlanEvidence(base: base, task: task,
                worker: workerEvidence.receipt, verifier: verifierEvidence.receipt,
                workerText: workerEvidence.text, verifierText: verifierEvidence.text)
            guard case .valid(let verifiedChange) = candidate else { return .noProposal }
            let proposal = try database.db.recordVerifiedStrategyPlanChange(base: base, task: task,
                worker: workerEvidence.receipt, verifier: verifierEvidence.receipt,
                workerText: workerEvidence.text, verifierText: verifierEvidence.text, change: verifiedChange.change)
            guard let claim = originalClaim, let authorize = originalAcceptanceAuthorization,
                  store.ownsAssessment(task.id, claim: claim), store.ownsDatabase(database),
                  !Task.isCancelled else { return .proposed }
            do {
                try authorize()
                guard store.ownsAssessment(task.id, claim: claim), store.isCommittedCurrent(task, owner: owner)
                else { return .proposed }
                return .accepted(try database.db.commitOriginalStrategyPlanAcceptance(proposal: proposal))
            } catch {
                AppLog.reportFailure("Apply original explicitly requested strategy revision", error: error)
                return .proposed
            }
        } catch {
            AppLog.reportFailure("Record verified strategy plan evidence or review proposal", error: error)
            return .noProposal
        }
    }
}
