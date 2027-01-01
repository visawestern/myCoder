import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Optional external-search authority for one expressly requested strategy comparison.
struct ExpectedTaskStrategySearchAuthorization: Sendable {
    private let bridge: DatabaseBridge
    private let scope: OrdinaryStoredHistoryScope
    private let taskID: UUID
    private let authoredText: String

    /// - Input: captured legacy child route/scope and the persisted active directive.
    /// - Output: narrow authority or nil; guided and nonregistered contexts remain unchanged.
    /// - What: never authorize based on the current visible workspace or a model-supplied instruction.
    /// - Dependencies: exact stored chat owner and active expected-task proof.
    init?(task: ExpectedTask, context: SubagentRunner.Context, bridge: DatabaseBridge) {
        guard OrchestratorWorkOrder.challengesApproach(task.text), context.capturedGuidance == nil,
              context.workingRoot == nil, context.parentSessionID.utf8.elementsEqual(task.sessionID.utf8),
              context.projectRoot.hasPrefix("/"), context.projectRoot != "/",
              context.directory.utf8.elementsEqual(context.projectRoot.utf8),
              let generation = bridge.db.startupReadReceipt else { return nil }
        let scope: OrdinaryStoredHistoryScope
        do {
            scope = try bridge.db.readOrdinaryHistoryScope(sessionID: task.sessionID,
                expectedDirectory: context.directory, expectedGeneration: generation)
            guard scope.owner.storedProjectID.utf8.elementsEqual(context.projectKey.utf8),
                  scope.owner.storedDirectory.utf8.elementsEqual(context.projectRoot.utf8),
                  try bridge.db.isExpectedStrategySearchCurrent(scope: scope, taskID: task.id,
                    authoredText: task.text, childID: nil) else { return nil }
        } catch {
            // Missing or stale storage evidence cannot mint authority.
            return nil
        }
        self.bridge = bridge
        self.scope = scope
        self.taskID = task.id
        self.authoredText = task.text
    }

    /// - Input: actual host-owned child identity.
    /// - Output: true only for the same active persisted task and child.
    /// - What: recheck on both sides of the external search, not once at enqueue.
    /// - Dependencies: exact storage receipt and cancellation.
    func current(childID: String) -> Bool {
        guard !Task.isCancelled else { return false }
        do {
            return try bridge.db.isExpectedStrategySearchCurrent(scope: scope, taskID: taskID,
                authoredText: authoredText, childID: childID)
        } catch {
            // A missing, terminal or foreign row denies search rather than guessing.
            return false
        }
    }

    /// - Input: public topic search terms only.
    /// - Output: true for a bounded, simple search phrase (not a generic data upload).
    /// - What: reject paths, URLs, quoted/code payloads and common secret-shaped inputs.
    ///   This is a narrow lexical guard, not a general private-data classifier.
    /// - Dependencies: Foundation character sets and exact query.
    static func permitsQuery(_ query: String) -> Bool {
        let allowed = CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: " .-_+#"))
        guard !query.isEmpty, query.utf8.count <= 256,
              query.utf8.elementsEqual(query.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
              query.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              query.split(separator: " ").allSatisfy({ $0.count <= 40 }) else { return false }
        return query.range(of: #"(?i)(?:\bsk[-_]|\bgh[pousr]_|\bgithub_pat_|\bbearer\b|\bapi[-_]?key\b|\bpassword\b|\btoken\b|\b[0-9]{1,3}(?:\.[0-9]{1,3}){3}\b)"#,
                           options: .regularExpression) == nil
    }
}

/// Runs expected tasks as parallel sub-agent chats with a concurrency cap,
/// then verifies each result before the task counts as done.
///
/// The dispatcher owns no model code: a `Worker` closure runs one child chat
/// (production: `SubagentRunner`), which keeps the whole flow testable with a
/// scripted model.
@MainActor
package final class ExpectedTaskDispatcher: ObservableObject {

    /// One child chat run: description, prompt, context → child id, final
    /// text, failure flag.
    package typealias Worker = (_ description: String,
                        _ prompt: String,
                        _ context: SubagentRunner.Context) async
        -> (childID: String, text: String, failed: Bool)

    private let store: ExpectedTaskStore
    private var semaphore: AsyncSemaphore
    private let worker: Worker
    private var running: [UUID: Task<Void, Never>] = [:]
    /// Tasks started and not yet finished, cancelled ones included: a
    /// cancelled run still holds its permit until its worker returns.
    private var inFlight = 0

    /// Effective intake limits (settings). Applied when the dispatcher is idle.
    package private(set) var limits: ExpectedTaskLimits = .default

    /// Posts a note into the main chat (sessionID, text). The chat panel wires
    /// it to the message store; tests collect the notes.
    package var noteSink: ((String, String) -> Void)?
    /// Reports have an ordinary host-written summary and typed display-only
    /// details; model/external text must never be promoted to assistant body.
    package var evidenceSink: ((String, Message) -> Void)?

    /// - Input: the task store (tests inject an in-memory one), the cap, and
    ///   an optional worker.
    package init(store: ExpectedTaskStore,
         maxConcurrent: Int = 3,
         worker: Worker? = nil) {
        self.store = store
        self.semaphore = AsyncSemaphore(limit: maxConcurrent)
        self.worker = worker ?? Self.defaultWorker
    }

    /// Production worker: a real child chat in the database.
    /// - Input: description, prompt, context
    /// - Output: child id, text, failed
    /// - What: production child chat
    /// - Dependencies: SubagentRunner
    package static func defaultWorker(description: String,
                              prompt: String,
                              context: SubagentRunner.Context) async
        -> (childID: String, text: String, failed: Bool) {
        await SubagentRunner.runExpectedTaskOrLegacy(description: description, prompt: prompt, context: context)
    }

    /// Apply settings limits. The semaphore is only rebuilt while idle: tasks
    /// already waiting on it must never be stranded. Idle means no run is in
    /// flight, a cancelled one still finishing included (audit 2026-12-11,
    /// F46): `cancel` drops the handle at once, so `running` alone could
    /// look empty while a permit was still held.
    /// - Input: limits
    /// - Output: none
    /// - What: rebuilds the semaphore only when idle
    /// - Dependencies: AsyncSemaphore, limits
    package func applyLimits(_ limits: ExpectedTaskLimits) {
        self.limits = limits
        guard inFlight == 0 else { return }
        semaphore = AsyncSemaphore(limit: limits.maxParallel)
    }

    /// Start a task in the background. The semaphore caps how many run at
    /// once; the returned handle lets tests await (or cancel) it.
    /// - Input: taskID, sessionID, context, prompt
    /// - Output: task handle or nil
    /// - What: starts under the parallel and per-chat caps
    /// - Dependencies: semaphore, store, limits
    @discardableResult
    package func enqueue(taskID: UUID,
                 sessionID: String,
                 context: SubagentRunner.Context,
                 prompt: String, originalAssessmentClaim: UUID? = nil,
                 originalAcceptanceAuthorization: DirectRequestDispatch.Authorization? = nil) -> Task<Void, Never>? {
        if let existing = running[taskID] { return existing }
        // Per-chat cap: leave the directive deferred instead of piling up.
        let active = store.tasks(for: sessionID).filter {
            OrchestratorIntakeLogic.activeStatuses.contains($0.status)
        }
        guard active.count < limits.maxPerChat,
              let admitted = store.tasks(for: sessionID).first(where: { $0.id == taskID }),
              admitted.sessionID.utf8.elementsEqual(sessionID.utf8) else { return nil }
        // The run acquires and releases the SAME semaphore even if
        // `applyLimits` swaps it meanwhile (F46).
        let gate = semaphore
        inFlight += 1
        let handle = Task { [weak self] in
            await gate.acquire()
            if let self, !Task.isCancelled {
                await self.run(task: admitted, context: context, prompt: prompt,
                    originalAssessmentClaim: originalAssessmentClaim,
                    originalAcceptanceAuthorization: originalAcceptanceAuthorization)
            }
            await gate.release()
            self?.running[taskID] = nil
            self?.inFlight -= 1
        }
        running[taskID] = handle
        return handle
    }

    /// Cancel a task: the in-flight child is cancelled and the task becomes
    /// terminal, so a late result can never overwrite it.
    /// - Input: taskID, sessionID
    /// - Output: none
    /// - What: cancels the handle and marks the task terminal
    /// - Dependencies: store.cancel
    package func cancel(taskID: UUID, sessionID: String) {
        running[taskID]?.cancel()
        running[taskID] = nil
        store.cancel(id: taskID, sessionID: sessionID)
    }

    /// Fresh terminal check against the store (F-ET-1): a store-only cancel
    /// does not cancel this dispatcher's Task, so the run must re-read the
    /// stored status after every await instead of trusting its snapshot.
    /// - Input: id задачи и сессия.
    /// - Output: true, если задачи нет или её статус терминален.
    /// - What: перечитывает стор перед каждой записью после await.
    /// - Dependencies: `ExpectedTaskStore`, `ExpectedTaskStatusLogic`.
    private func isNowTerminal(taskID: UUID, sessionID: String) -> Bool {
        guard let current = store.tasks(for: sessionID).first(where: { $0.id == taskID }) else {
            return true
        }
        return ExpectedTaskStatusLogic.isTerminal(current.status)
    }

    // MARK: - One task

    /// - Input: original active parent snapshot and its captured worker authorization.
    /// - Output: true for an admitted request; otherwise at most a checked failed task.
    /// - What: retire an unavailable worker without accepting its late result or borrowing a new route.
    /// - Dependencies: exact persisted owner CAS, active task phase and original request authorization.
    private func admitsExpectedParent(_ context: SubagentRunner.Context, task: ExpectedTask) -> Bool {
        guard !Task.isCancelled, !isNowTerminal(taskID: task.id, sessionID: task.sessionID) else { return false }
        guard let owner = context.expectedTaskChildOwner else { return true }
        if let authorize = context.requestAuthorization {
            do {
                try authorize()
                // Authorization alone can reenter the UI or validate only the route;
                // the exact prior active image still owns this physical dispatch.
                return store.isCommittedCurrent(task, owner: owner)
            } catch {
                // A rejected captured route cannot authorize model work or its result.
            }
        }
        // An unavailable worker is terminal only when the exact active parent
        // and its original saved primary still commit. A replaced owner/row is
        // not ours to settle. Never publish evidence or attach a late child.
        guard [.runningParallel, .verifying].contains(task.status) else { return false }
        _ = store.update(id: task.id, sessionID: task.sessionID, expected: task, owner: owner) {
            if ExpectedTaskStatusLogic.transition(&$0, to: .failed) {
                $0.reason = "The captured worker route is no longer available; no late result was accepted."
            }
        }
        return false
    }

    /// - Input: host summary, original child provenance and returned evidence.
    /// - Output: a visible report whose details do not enter raw dialogue.
    /// - What: retain user-visible child reports without granting them authority.
    /// - Dependencies: Message, orchestratorNote, evidenceSink.
    private func publishEvidence(sessionID: String, summary: String, source: String, text: String) {
        let detail = OrchestratorEvidenceReportNote.make(source: source, text: text,
                                                         language: LocalizationRuntime.currentLanguage)
        let message = Message(role: .assistant, content: summary, agentName: "orchestrator",
                              parts: [.text(summary), .orchestratorNote(detail)], isFinished: true)
        evidenceSink?(sessionID, message)
    }

    /// - Input: original queue snapshot, context and prompt.
    /// - Output: none; every externally visible status is verified persisted first.
    /// - What: preserve the pre-await task image; a stale callback or refused write never publishes green.
    /// - Dependencies: exact task CAS, original owner and worker verification.
    private func run(task: ExpectedTask, context: SubagentRunner.Context, prompt: String,
        originalAssessmentClaim: UUID?, originalAcceptanceAuthorization: DirectRequestDispatch.Authorization?) async {
        let taskID = task.id, sessionID = task.sessionID, owner = context.expectedTaskChildOwner
        guard [.pending, .deferred, .assessing].contains(task.status),
              !isNowTerminal(taskID: taskID, sessionID: sessionID),
              store.update(id: taskID, sessionID: sessionID, expected: task, owner: owner, { stored in
                  if stored.status == .pending || stored.status == .deferred {
                      _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
                  }
                  _ = ExpectedTaskStatusLogic.transition(&stored, to: .runningParallel)
                  stored.disposition = .parallel
              }),
              let runningTask = currentTask(taskID: taskID, sessionID: sessionID, status: .runningParallel),
              admitsExpectedParent(context, task: runningTask) else { return }
        let title = String(task.text.prefix(80))
        noteSink?(sessionID, "⚡️ Parallel sub-agent launched: \(title). Before commit, wait for its result and verify it.")
        guard admitsExpectedParent(context, task: runningTask) else { return }
        // A strategy objection is local history, not its model-facing role.
        let research = OrchestratorWorkOrder.challengesApproach(task.text)
        let planEvidence = research ? ExpectedStrategyPlanCapture.prepare(task: runningTask, context: context, store: store,
            originalAssessmentClaim: originalAssessmentClaim, originalAcceptanceAuthorization: originalAcceptanceAuthorization) : nil
        let workerContext = research ? store.strategyResearchContext(task: task, context: context) : context
        let workerInput = planEvidence?.capturing(workerContext, phase: .worker) ?? workerContext
        let workerPrompt = planEvidence?.workerPrompt(prompt) ?? prompt
        let outcome = await worker(research ? "Task: Independent strategy research" : "Task: \(task.text)", workerPrompt, workerInput)
        guard admitsExpectedParent(context, task: runningTask) else { return }
        await finishWorker(task: runningTask, context: context, workerContext: workerContext,
            outcome: outcome, research: research, title: title, prompt: prompt, planEvidence: planEvidence)
    }

    /// - Input: exact snapshot captured before the worker awaited.
    /// - Output: failed state or admitted verifying phase, only following a successful CAS.
    /// - What: child result and next phase are one persisted mutation.
    /// - Dependencies: original owner, expected store and verifier.
    private func finishWorker(task: ExpectedTask, context: SubagentRunner.Context, workerContext: SubagentRunner.Context,
        outcome: (childID: String, text: String, failed: Bool), research: Bool, title: String, prompt: String,
        planEvidence: ExpectedStrategyPlanCapture?) async {
        let taskID = task.id, sessionID = task.sessionID, owner = context.expectedTaskChildOwner
        let committed = store.update(id: taskID, sessionID: sessionID, expected: task, owner: owner) { stored in
            if !outcome.childID.isEmpty { stored.childSessionID = outcome.childID }
            if outcome.failed {
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .failed)
                stored.reason = String(outcome.text.prefix(OrchestratorIntakeLogic.maxReasonLength))
            } else {
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .verifying)
            }
        }
        guard committed else { return }
        if outcome.failed {
            publishEvidence(sessionID: sessionID, summary: "❌ Parallel sub-agent failed: \(title).",
                            source: "Worker \(outcome.childID)", text: outcome.text)
            return
        }
        guard let verifying = currentTask(taskID: taskID, sessionID: sessionID, status: .verifying),
              admitsExpectedParent(context, task: verifying) else { return }
        // An explicit strategy comparison requires independent evidence; routine review settings do not waive it.
        guard research || (task.verifyRequired && limits.verifyRequired) else {
            _ = store.update(id: taskID, sessionID: sessionID, expected: verifying, owner: owner) { stored in
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .done)
                stored.reason = "verification disabled by settings"
            }
            return
        }
        let candidate = planEvidence?.candidate(from: outcome, task: verifying) ?? .none
        let verifierInput = planEvidence?.capturing(workerContext, phase: .verifier) ?? workerContext
        let check = ExpectedTaskVerificationLogic.verificationPrompt(task: task, result: outcome.text, assignment: prompt)
        let verifiedPrompt = planEvidence?.verificationPrompt(check, candidate: candidate) ?? candidate.verifierPrompt(check)
        let verification = await worker(
            research ? "Verify: Independent strategy research" : "Verify: \(task.text)", verifiedPrompt, verifierInput)
        guard admitsExpectedParent(context, task: verifying) else { return }
        finishVerification(task: verifying, context: context, outcome: outcome,
            verification: verification, research: research, title: title, planEvidence: planEvidence, candidate: candidate)
    }

    /// - Input: exact pre-verifier task image and observed result.
    /// - Output: terminal task note/report only after the row and owner actually committed.
    /// - What: a rejected status UPDATE cannot publish a green verification.
    /// - Dependencies: verification verdict and persisted task CAS.
    private func finishVerification(task: ExpectedTask, context: SubagentRunner.Context,
        outcome: (childID: String, text: String, failed: Bool),
        verification: (childID: String, text: String, failed: Bool), research: Bool, title: String,
        planEvidence: ExpectedStrategyPlanCapture?, candidate: StrategyPlanCandidateAttempt) {
        let taskID = task.id, sessionID = task.sessionID, owner = context.expectedTaskChildOwner
        let ordinaryVerdict: VerificationVerdict = verification.failed
            ? .fail("verifier did not complete; see the verifier chat")
            : ExpectedTaskVerificationLogic.verdict(from: verification.text, strategy: research)
        let verdict = candidate.verdict(ordinaryVerdict, verifierText: verification.text)
        guard store.update(id: taskID, sessionID: sessionID, expected: task, owner: owner, { stored in
            if !verification.childID.isEmpty { stored.verifySessionID = verification.childID }
            switch verdict {
            case .pass:
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .done)
                stored.reason = research ? String(outcome.text.prefix(OrchestratorIntakeLogic.maxReasonLength)) : nil
            case .fail(let reason):
                _ = ExpectedTaskStatusLogic.transition(&stored, to: .failed)
                stored.reason = reason
            }
        }) else { return }
        switch verdict {
        case .pass:
            guard let committed = currentTask(taskID: taskID, sessionID: sessionID, status: .done) else { return }
            // Independent typed evidence never grants its own mutation. Only the separately captured
            // original explicit human revision command can authorize the checked graph transaction.
            let settlement = planEvidence?.recordIfVerified(task: committed, worker: outcome, verifier: verification,
                candidate: candidate, store: store) ?? .noProposal
            if case .accepted(let receipt) = settlement, let owner {
                store.publishReviewedPlanAcceptance(receipt, task: committed, owner: owner)
            }
            // Published acceptance can synchronously reenter/reset the owner before the next notice.
            guard store.isCommittedCurrent(committed, owner: owner) else { return }
            noteSink?(sessionID, "✅ Parallel sub-agent finished and verified: \(title).")
            if research, store.isCommittedCurrent(committed, owner: owner) {
                let summary: String
                if case .accepted(let receipt) = settlement {
                    summary = "Independent comparison and typed plan verified. Original requested plan revision applied (version \(receipt.version))."
                } else if case .proposed = settlement {
                    summary = "Independent comparison checked. Typed plan proposal saved for review; active plan unchanged."
                } else if case .valid = candidate {
                    summary = "Independent comparison checked. Typed plan proposal could not be saved; active plan unchanged."
                } else {
                    summary = "Independent comparison checked. Review the displayed evidence before choosing a strategy."
                }
                publishEvidence(sessionID: sessionID, summary: summary,
                    source: "Worker \(outcome.childID); verifier \(verification.childID)", text: outcome.text)
            }
        case .fail:
            guard let committed = currentTask(taskID: taskID, sessionID: sessionID, status: .failed) else { return }
            let summary = "❌ Parallel sub-agent failed verification: \(title)."
            noteSink?(sessionID, summary)
            guard store.isCommittedCurrent(committed, owner: owner) else { return }
            publishEvidence(sessionID: sessionID, summary: "Verifier explanation (see details).",
                            source: "Verifier \(verification.childID)", text: verification.text)
        }
    }

    /// - Input: task identity and required persisted phase.
    /// - Output: exact current cache image for the next await.
    /// - What: never recapture another task or a terminal row.
    /// - Dependencies: committed ExpectedTaskStore.
    private func currentTask(taskID: UUID, sessionID: String, status: ExpectedTask.Status) -> ExpectedTask? {
        store.tasks(for: sessionID).first {
            $0.id == taskID && $0.sessionID.utf8.elementsEqual(sessionID.utf8) && $0.status == status
        }
    }

}
