import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Exact originating owner and committed versioned spec receipt; not a live selected-project command.
package struct ReviewedPlanAcceptancePublication: Sendable {
    package let epoch: UUID
    package let receipt: StrategyPlanAcceptanceReceipt
    package let owner: ExpectedTaskChildOwner
}

/// In-memory view over persisted `ExpectedTask` rows, one list per chat.
/// Every mutation writes through to the program database, so a relaunch
/// restores the queue instead of losing directives.
@MainActor
package final class ExpectedTaskStore: ObservableObject {

    @Published package private(set) var tasksBySessionID: [String: [ExpectedTask]] = [:]

    @Published package private(set) var reviewedPlanAcceptancePublications: [Data: ReviewedPlanAcceptancePublication] = [:]

    private let bridge: DatabaseBridge
    package let originalStrategyReplans = OriginalStrategyReplanConsentRegistry()
    private var assessmentClaims: [UUID: UUID] = [:]
    private var mutatingTaskCache = false

    /// - Input: the database bridge (tests inject an in-memory one);
    ///   `markInterrupted` clears the in-flight statuses left by a crash.
    package init(bridge: DatabaseBridge = .shared, markInterrupted: Bool = true) {
        self.bridge = bridge
        if markInterrupted {
            bridge.markInFlightExpectedTasksInterrupted()
        }
    }

    /// - Input: the actual owning database bridge.
    /// - Output: true only for this store's exact persistence domain.
    /// - What: prevent another window/test store from lending its in-memory task cache.
    /// - Dependencies: the injected DatabaseBridge.
    package func ownsDatabase(_ database: DatabaseBridge) -> Bool { bridge === database }

    /// - Input: the cached exact active directive.
    /// - Output: one claim before publishing assessing, or nil for another claimant.
    /// - What: a reentrant/deferred checkpoint cannot launch a second model for the same directive.
    /// - Dependencies: legal expected-task transitions and the original persisted cache.
    package func claimAssessment(_ task: ExpectedTask, owner: ExpectedTaskChildOwner? = nil) -> UUID? {
        guard !mutatingTaskCache, assessmentClaims[task.id] == nil,
              let current = tasks(for: task.sessionID).first(where: { $0.id == task.id }),
              current.sessionID.utf8.elementsEqual(task.sessionID.utf8),
              current.text.utf8.elementsEqual(task.text.utf8),
              ExpectedTaskStatusLogic.canTransition(from: current.status, to: .assessing) else { return nil }
        let claim = UUID()
        assessmentClaims[task.id] = claim
        guard update(id: task.id, sessionID: task.sessionID, owner: owner, { stored in
            _ = ExpectedTaskStatusLogic.transition(&stored, to: .assessing)
        }) else {
            finishAssessment(task.id, claim: claim)
            return nil
        }
        return claim
    }

    /// - Input: original task and optional exact assessment nonce.
    /// - Output: whether one assessment owns this task.
    /// - What: no stale result can alter a replacement claim.
    /// - Dependencies: assessmentClaims.
    package func ownsAssessment(_ taskID: UUID, claim: UUID? = nil) -> Bool {
        guard let active = assessmentClaims[taskID] else { return false }
        return claim.map { active == $0 } ?? true
    }

    /// - Input: original task and its exact nonce.
    /// - Output: none.
    /// - What: only the original assessor relinquishes its claim.
    /// - Dependencies: assessmentClaims.
    package func finishAssessment(_ taskID: UUID, claim: UUID) {
        guard assessmentClaims[taskID] == claim else { return }
        originalStrategyReplans.retire(taskID: taskID)
        assessmentClaims[taskID] = nil
    }

    /// Load one chat's tasks from the database into the published cache.
    /// - Input: sessionID
    /// - Output: none
    /// - What: replaces the cached list from the database
    /// - Dependencies: DatabaseBridge.expectedTasks
    package func load(sessionID: String) {
        guard !mutatingTaskCache else { return }
        mutatingTaskCache = true
        defer { mutatingTaskCache = false }
        var tasks = bridge.expectedTasks(sessionId: sessionID)
        // Восстановление после краха (F-ET-3): interrupted не имеет пути
        // вперёд сам по себе — ведём его через легальные assessing→deferred,
        // чтобы существующий reevaluate подобрал директиву снова.
        for index in tasks.indices where tasks[index].status == .interrupted {
            let previous = tasks[index]
            var recovered = previous
            if ExpectedTaskStatusLogic.transition(&recovered, to: .assessing) {
                _ = ExpectedTaskStatusLogic.transition(&recovered, to: .deferred)
                do {
                    if try bridge.db.compareAndUpdateExpectedTask(expected: previous, replacement: recovered) {
                        tasks[index] = recovered
                    }
                } catch { AppLog.reportFailure("Recover expected task", error: error) }
            }
        }
        tasksBySessionID[sessionID] = tasks
    }

    /// Persist a new task and show it immediately.
    /// - Input: task
    /// - Output: none
    /// - What: persists then appends to the cache
    /// - Dependencies: DatabaseBridge.insertExpectedTask
    package func add(_ task: ExpectedTask) {
        bridge.insertExpectedTask(task)
        tasksBySessionID[task.sessionID, default: []].append(task)
    }

    /// - Input: exact pre-clear busy or idle strategy directive and original direct composer capture.
    /// - Output: true only after the original task was actually inserted.
    /// - What: keep an unsuccessful idle draft; no phantom cached task or invented original consent.
    /// - Dependencies: durable pending insert, one-use binding and publication order.
    package func addPreparedOriginalStrategyReplan(_ task: ExpectedTask, capture: OriginalStrategyReplanCapture) -> Bool {
        guard !mutatingTaskCache else { return false }
        mutatingTaskCache = true
        defer { mutatingTaskCache = false }
        guard originalStrategyReplans.insertAndRegister(capture, task: task, database: bridge) else { return false }
        tasksBySessionID[task.sessionID, default: []].append(task)
        return true
    }

    /// - Input: exact originating task, physical owner and committed accepted revision.
    /// - Output: same-session read-only refresh publication, not an update to another plan.
    /// - What: notify only after the actual committed graph and terminal task have round-tripped.
    /// - Dependencies: verified Storage receipt and exact current parent.
    func publishReviewedPlanAcceptance(_ receipt: StrategyPlanAcceptanceReceipt,
        task: ExpectedTask, owner: ExpectedTaskChildOwner) {
        guard task.status == .done, task.id == owner.taskID,
              task.sessionID.utf8.elementsEqual(owner.scope.owner.sessionID.utf8),
              isCommittedCurrent(task, owner: owner) else { return }
        reviewedPlanAcceptancePublications[Data(task.sessionID.utf8)] = .init(epoch: UUID(), receipt: receipt, owner: owner)
    }

    /// - Input: exact chat identity.
    /// - Output: latest accepted-revision refresh receipt for this chat, or nil.
    /// - What: no path/global selection fallback and no mutation authority from presentation.
    /// - Dependencies: original UTF-8 owner key.
    package func reviewedPlanAcceptance(for sessionID: String) -> ReviewedPlanAcceptancePublication? {
        reviewedPlanAcceptancePublications[Data(sessionID.utf8)]
    }

    /// - Input: exact chat identity.
    /// - Output: newly accepted-plan UI refresh epoch for that chat only.
    /// - What: allow a checked reader to refresh without replacing the execution todo list.
    /// - Dependencies: reviewedPlanAcceptance.
    package func reviewedPlanPresentationEpoch(for sessionID: String) -> UUID? {
        reviewedPlanAcceptance(for: sessionID)?.epoch
    }

    /// - Input: active expected-task directive and the preexisting child context.
    /// - Output: read-only research context with search only when exact storage proves the owner.
    /// - What: preserve the generic worker tool contract; never add mutation or an unbound search.
    /// - Dependencies: injected store bridge and narrow ExpectedTaskStrategySearchAuthorization.
    func strategyResearchContext(task: ExpectedTask, context: SubagentRunner.Context) -> SubagentRunner.Context {
        var copy = context
        copy.allowedTools.formIntersection(SubagentRunner.readOnlyTools)
        copy.strategySearchAuthorization = .init(task: task, context: copy, bridge: bridge)
        if copy.strategySearchAuthorization != nil {
            copy.allowedTools.insert(WebEmulatedTool.webSearch.rawValue)
        }
        return copy
    }

    /// - Input: exact cached directive and optional original physical parent plus mutation.
    /// - Output: true only after a verified durable update and matching cache publication.
    /// - What: do not publish a false status or overwrite another store's newer row.
    /// - Dependencies: checked database compare-and-set.
    @discardableResult
    package func update(id: UUID, sessionID: String, expected: ExpectedTask? = nil,
                        owner: ExpectedTaskChildOwner? = nil, _ body: (inout ExpectedTask) -> Void) -> Bool {
        guard !mutatingTaskCache, var tasks = tasksBySessionID[sessionID],
              let index = tasks.firstIndex(where: { $0.id == id }),
              tasks[index].sessionID.utf8.elementsEqual(sessionID.utf8) else { return false }
        mutatingTaskCache = true
        defer { mutatingTaskCache = false }
        let original = expected ?? tasks[index]
        guard original.id == id, original.sessionID.utf8.elementsEqual(sessionID.utf8),
              original.text.utf8.elementsEqual(tasks[index].text.utf8) else { return false }
        var replacement = original
        body(&replacement)
        do {
            guard try bridge.db.compareAndUpdateExpectedTask(expected: original, replacement: replacement, owner: owner)
            else { return false }
            // Assessment stores its immediate parallel decision in an interim deferred image.
            // Only that same live assessment may carry original consent to the worker.
            let trueDeferral = replacement.status == .deferred
                && (replacement.disposition != .parallel || assessmentClaims[replacement.id] == nil)
            if replacement.isTerminal || trueDeferral || replacement.status == .queuedInline {
                originalStrategyReplans.retire(taskID: replacement.id)
            }
            tasks[index] = replacement
            tasksBySessionID[sessionID] = tasks
            return try bridge.db.isExpectedTaskCASCurrent(replacement, owner: owner)
        } catch {
            AppLog.reportFailure("Commit expected task update", error: error)
            return false
        }
    }

    /// - Input: just committed task image and optional original physical owner.
    /// - Output: true only for the same persisted task, never cache-only.
    /// - What: recheck between outward notifications when an earlier callback may retire storage.
    /// - Dependencies: checked database read.
    package func isCommittedCurrent(_ task: ExpectedTask, owner: ExpectedTaskChildOwner? = nil) -> Bool {
        do { return try bridge.db.isExpectedTaskCASCurrent(task, owner: owner) }
        catch { return false }
    }

    /// - Input: typed queue settlement already committed atomically with the saved user row.
    /// - Output: current cache adopted that exact persisted terminal image or false.
    /// - What: never write the expected-task row again after its human transaction.
    /// - Dependencies: explicit storage identity and exact current task image.
    package func publishCommittedQueuedSettlement(_ settlement: QueuedExpectedTaskSettlement) -> Bool {
        let task = settlement.replacement
        guard !mutatingTaskCache, settlement.belongs(to: bridge.db),
              var tasks = tasksBySessionID[task.sessionID],
              let index = tasks.firstIndex(where: { $0.id == task.id }),
              tasks[index].sessionID.utf8.elementsEqual(task.sessionID.utf8),
              tasks[index].text.utf8.elementsEqual(task.text.utf8) else { return false }
        mutatingTaskCache = true
        defer { mutatingTaskCache = false }
        do {
            guard try bridge.db.isQueuedExpectedTaskSettlementCurrent(settlement) else { return false }
            if task.isTerminal { originalStrategyReplans.retire(taskID: task.id) }
            tasks[index] = task
            tasksBySessionID[task.sessionID] = tasks
            return try bridge.db.isQueuedExpectedTaskSettlementCurrent(settlement)
        } catch {
            AppLog.reportFailure("Publish committed queued task", error: error)
            return false
        }
    }

    /// Convenience for the cancel button.
    /// - Input: id, sessionID
    /// - Output: none
    /// - What: legal transition to cancelled
    /// - Dependencies: ExpectedTaskStatusLogic
    package func cancel(id: UUID, sessionID: String) {
        update(id: id, sessionID: sessionID) { task in
            _ = ExpectedTaskStatusLogic.transition(&task, to: .cancelled)
        }
    }

    /// - Input: sessionID
    /// - Output: cached tasks
    /// - What: one chat's list
    /// - Dependencies: tasksBySessionID
    package func tasks(for sessionID: String) -> [ExpectedTask] {
        tasksBySessionID[sessionID] ?? []
    }

    /// - Input: visible chat and callbacks for work snapshots, inline dispatch, assessment and queue restoration.
    /// - Output: none.
    /// - What: reevaluates ready deferred directives in other chats, then the visible chat's directives.
    /// - Dependencies: `allActiveTasks`, `tasks(for:)`, `OrchestratorIntakeLogic.shouldExecuteNow`.
    package func reevaluateDeferred(
        in sessionID: String,
        snapshot: @MainActor (ExpectedTask) -> ChatWorkSnapshot,
        executeInline: @MainActor (ExpectedTask) -> Void,
        assess: @MainActor (ExpectedTask) -> Void,
        restoreQueue: @MainActor ([ExpectedTask]) -> Void
    ) {
        // A hidden chat can finish a turn too. Do not ask its planner again.
        for task in allActiveTasks() where task.sessionID != sessionID && task.status == .deferred
            && OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: snapshot(task)) {
            executeInline(task)
        }

        guard !sessionID.isEmpty else { return }
        let tasks = tasks(for: sessionID)
        // Keep the crash-recovery fallback for interrupted rows that did
        // not pass through load(sessionID:).
        for task in tasks where task.status == .deferred || task.status == .interrupted {
            if OrchestratorIntakeLogic.shouldExecuteNow(task, snapshot: snapshot(task)) {
                executeInline(task)
            } else {
                assess(task)
            }
        }
        restoreQueue(tasks)
    }

    /// One task by id, across the loaded chats.
    /// - Input: id
    /// - Output: task or nil
    /// - What: searches all loaded chats
    /// - Dependencies: tasksBySessionID
    package func task(id: UUID) -> ExpectedTask? {
        tasksBySessionID.values.lazy.flatMap { $0 }.first { $0.id == id }
    }

    /// Tasks that are not finished, across every loaded chat. The commit gate
    /// reads this.
    /// - Input: none
    /// - Output: non-terminal tasks
    /// - What: flattens and filters every loaded chat
    /// - Dependencies: isTerminal
    package func allActiveTasks() -> [ExpectedTask] {
        tasksBySessionID.values.flatMap { $0 }.filter { !$0.isTerminal }
    }
}
