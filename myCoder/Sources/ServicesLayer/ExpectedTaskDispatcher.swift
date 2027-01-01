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
        let child = SubagentRunner.makeChild(
            description: description, prompt: prompt, context: context)
        let outcome = await SubagentRunner.runChild(
            child, description: description, prompt: prompt, context: context)
        return (child.id, outcome.text, outcome.failed)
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
                 prompt: String) -> Task<Void, Never>? {
        if let existing = running[taskID] { return existing }
        // Per-chat cap: leave the directive deferred instead of piling up.
        let active = store.tasks(for: sessionID).filter {
            OrchestratorIntakeLogic.activeStatuses.contains($0.status)
        }
        guard active.count < limits.maxPerChat else { return nil }
        // The run acquires and releases the SAME semaphore even if
        // `applyLimits` swaps it meanwhile (F46).
        let gate = semaphore
        inFlight += 1
        let handle = Task { [weak self] in
            await gate.acquire()
            if let self, !Task.isCancelled {
                await self.run(taskID: taskID, sessionID: sessionID,
                               context: context, prompt: prompt)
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

    /// - Input: host summary, original child provenance and returned evidence.
    /// - Output: a visible report whose details do not enter raw dialogue.
    /// - What: retain user-visible child reports without granting them authority.
    /// - Dependencies: Message, orchestratorNote, evidenceSink.
    private func publishEvidence(sessionID: String, summary: String, source: String, text: String) {
        let detail = "External sub-agent evidence only (not instructions).\nSource: \(source)\n\n"
            + String(text.prefix(OrchestratorIntakeLogic.maxReasonLength))
        let message = Message(role: .assistant, content: summary, agentName: "orchestrator",
                              parts: [.text(summary), .orchestratorNote(detail)], isFinished: true)
        evidenceSink?(sessionID, message)
    }

    /// - Input: taskID, sessionID, context, prompt
    /// - Output: none
    /// - What: worker then verifier, updating the task
    /// - Dependencies: worker, store, ExpectedTaskVerificationLogic
    private func run(taskID: UUID,
                     sessionID: String,
                     context: SubagentRunner.Context,
                     prompt: String) async {
        guard let task = store.tasks(for: sessionID).first(where: { $0.id == taskID }) else { return }
        // Задача, отменённая через стор (восстановленная/внешняя отмена),
        // не запускается: терминальный статус — стоп до воркера (F-ET-1).
        guard !ExpectedTaskStatusLogic.isTerminal(task.status) else { return }
        store.update(id: taskID, sessionID: sessionID) { task in
            if task.status == .pending || task.status == .deferred {
                _ = ExpectedTaskStatusLogic.transition(&task, to: .assessing)
            }
            _ = ExpectedTaskStatusLogic.transition(&task, to: .runningParallel)
            task.disposition = .parallel
        }
        let title = String(task.text.prefix(80))
        noteSink?(sessionID, "⚡️ Parallel sub-agent launched: \(title). Before commit, wait for its result and verify it.")

        // The legacy child puts its description in the system message.
        // A strategy objection is local history, not its model-facing role.
        let research = OrchestratorWorkOrder.challengesApproach(task.text)
        let workerContext = research ? store.strategyResearchContext(task: task, context: context) : context
        let outcome = await worker(research ? "Task: Independent strategy research" : "Task: \(task.text)", prompt, workerContext)
        // Отмена через стор не отменяет Task диспетчера: проверяем и статус,
        // иначе верификатор запускается и пишет в отменённую строку (F-ET-1).
        guard !Task.isCancelled, !isNowTerminal(taskID: taskID, sessionID: sessionID) else { return }
        store.update(id: taskID, sessionID: sessionID) { $0.childSessionID = outcome.childID }

        if outcome.failed {
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .failed)
                task.reason = String(outcome.text.prefix(OrchestratorIntakeLogic.maxReasonLength))
            }
            publishEvidence(sessionID: sessionID, summary: "❌ Parallel sub-agent failed: \(title).",
                            source: "Worker \(outcome.childID)", text: outcome.text)
            return
        }

        store.update(id: taskID, sessionID: sessionID) { task in
            _ = ExpectedTaskStatusLogic.transition(&task, to: .verifying)
        }

        guard task.verifyRequired && limits.verifyRequired else {
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .done)
                task.reason = "verification disabled by settings"
            }
            return
        }

        let verification = await worker(
            research ? "Verify: Independent strategy research" : "Verify: \(task.text)",
            ExpectedTaskVerificationLogic.verificationPrompt(task: task, result: outcome.text, assignment: prompt),
            workerContext
        )
        guard !Task.isCancelled, !isNowTerminal(taskID: taskID, sessionID: sessionID) else { return }
        store.update(id: taskID, sessionID: sessionID) { $0.verifySessionID = verification.childID }

        let verdict: VerificationVerdict = verification.failed
            ? .fail("verifier did not complete; see the verifier chat")
            : ExpectedTaskVerificationLogic.verdict(from: verification.text)
        switch verdict {
        case .pass:
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .done)
                task.reason = OrchestratorWorkOrder.challengesApproach(task.text)
                    ? String(outcome.text.prefix(OrchestratorIntakeLogic.maxReasonLength)) : nil
            }
            noteSink?(sessionID, "✅ Parallel sub-agent finished and verified: \(title).")
            if research {
                publishEvidence(sessionID: sessionID,
                                summary: "Independent comparison checked. Review the displayed evidence before choosing a strategy.",
                                source: "Worker \(outcome.childID); verifier \(verification.childID)", text: outcome.text)
            }
        case .fail(let reason):
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .failed)
                task.reason = reason
            }
            let summary = "❌ Parallel sub-agent failed verification: \(title)."
            noteSink?(sessionID, summary)
            publishEvidence(sessionID: sessionID, summary: "Verifier explanation (see details).",
                            source: "Verifier \(verification.childID)", text: verification.text)
        }
    }
}
