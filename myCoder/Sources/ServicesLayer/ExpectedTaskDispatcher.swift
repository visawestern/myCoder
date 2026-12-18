import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Runs expected tasks as parallel sub-agent chats with a concurrency cap,
/// then verifies each result before the task counts as done.
///
/// The dispatcher owns no model code: a `Worker` closure runs one child chat
/// (production: `SubagentRunner`), which keeps the whole flow testable with a
/// scripted model.
@MainActor
package final class ExpectedTaskDispatcher: ObservableObject {
    package static let shared = ExpectedTaskDispatcher()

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

    /// - Input: the task store (tests inject an in-memory one), the cap, and
    ///   an optional worker.
    package init(store: ExpectedTaskStore? = nil,
         maxConcurrent: Int = 3,
         worker: Worker? = nil) {
        // Resolved inside the main-actor init: a default argument would be
        // evaluated in the caller's (possibly nonisolated) context.
        self.store = store ?? .shared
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

        let outcome = await worker("Task: \(task.text)", prompt, context)
        // Отмена через стор не отменяет Task диспетчера: проверяем и статус,
        // иначе верификатор запускается и пишет в отменённую строку (F-ET-1).
        guard !Task.isCancelled, !isNowTerminal(taskID: taskID, sessionID: sessionID) else { return }
        store.update(id: taskID, sessionID: sessionID) { $0.childSessionID = outcome.childID }

        if outcome.failed {
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .failed)
                task.reason = String(outcome.text.prefix(OrchestratorIntakeLogic.maxReasonLength))
            }
            noteSink?(sessionID, "❌ Parallel sub-agent failed: \(title) — \(String(outcome.text.prefix(120)))")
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
            "Verify: \(task.text)",
            ExpectedTaskVerificationLogic.verificationPrompt(task: task, result: outcome.text),
            context
        )
        guard !Task.isCancelled, !isNowTerminal(taskID: taskID, sessionID: sessionID) else { return }
        store.update(id: taskID, sessionID: sessionID) { $0.verifySessionID = verification.childID }

        switch ExpectedTaskVerificationLogic.verdict(from: verification.text) {
        case .pass:
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .done)
                task.reason = nil
            }
            noteSink?(sessionID, "✅ Parallel sub-agent finished and verified: \(title).")
        case .fail(let reason):
            store.update(id: taskID, sessionID: sessionID) { task in
                _ = ExpectedTaskStatusLogic.transition(&task, to: .failed)
                task.reason = reason
            }
            noteSink?(sessionID, "❌ Parallel sub-agent failed verification: \(title) — \(reason)")
        }
    }
}
