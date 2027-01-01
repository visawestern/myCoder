import Foundation
import MyCoderCore
import MyCoderStorage

/// Only the actual original composer submit can mint this short-lived
/// host capture. A queued, generated, HTTP or copied instruction is ineligible.
package enum OriginalStrategyReplanSource: Sendable {
    case directComposerHuman, generated, queuedOrAPI
}

@MainActor
package final class OriginalStrategyReplanCapture {
    private let database: DatabaseBridge
    private let scope: OrdinaryStoredHistoryScope
    private let persisted: ComposerLaunchStorageWitness
    private let originalTaskID: UUID
    private let originalText: Data
    private let originalCreatedAt: Int64
    private var used = false
    package let route: ExpectedTaskOwnerRoute

    private init(database: DatabaseBridge, scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
        task: ExpectedTask, route: ExpectedTaskOwnerRoute) {
        self.database = database
        self.scope = scope
        self.persisted = persisted
        self.originalTaskID = task.id
        self.originalText = Data(task.text.utf8)
        self.originalCreatedAt = Int64(task.createdAt.timeIntervalSince1970)
        self.route = route
    }

    /// - Input: actual host composer provenance, original immutable draft task and same saved owner before clearing.
    /// - Output: an opaque unbound capture, never a task or plan authorization for another source.
    /// - What: ordinary strategy questions, generated/queued text and ambiguous imperatives do not mint consent.
    /// - Dependencies: explicit literal intent and saved owner route capture.
    package static func capture(source: OriginalStrategyReplanSource, plainRequest: Bool, task: ExpectedTask,
        database: DatabaseBridge, scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness)
        throws -> OriginalStrategyReplanCapture? {
        guard case .directComposerHuman = source, plainRequest, task.status == .pending,
              task.files.isEmpty, task.images.isEmpty,
              task.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8),
              StrategyExplicitReplanIntent.matches(task.text)
        else { return nil }
        let route = try database.db.captureOriginalStrategyReplanRoute(scope: scope, persisted: persisted, newTaskID: task.id)
        return .init(database: database, scope: scope, persisted: persisted, task: task, route: route)
    }

    /// - Input: the same originally authored task after actual persisted insertion.
    /// - Output: one exact task witness or refusal; this capture cannot retry with a new ID/owner.
    /// - What: draft clearing and DB failures cannot create a later borrowed authorization.
    /// - Dependencies: checked physical task binding.
    fileprivate func bind(task: ExpectedTask, database: DatabaseBridge) throws -> OriginalStrategyReplanTaskWitness? {
        guard claimOriginal(task: task, database: database) else { return nil }
        return try database.db.bindOriginalStrategyReplanTask(scope: scope, persisted: persisted, route: route, task: task)
    }
    /// - Input: same genuine original owner and uninserted exact directive.
    /// - Output: one committed pending physical task witness or refusal.
    /// - What: atomic original insert/readback before UI consumes the original draft.
    /// - Dependencies: one-use captured bytes and exact Storage transaction.
    fileprivate func insertAndBind(task: ExpectedTask, database: DatabaseBridge) throws -> OriginalStrategyReplanTaskWitness? {
        guard claimOriginal(task: task, database: database) else { return nil }
        return try database.db.insertOriginalStrategyReplanTask(scope: scope, persisted: persisted, route: route, task: task)
    }

    /// - Input: actual candidate task and explicit owning database.
    /// - Output: true for one matching captured original attempt only.
    /// - What: failure is sticky; a new user submission must capture its own identity.
    /// - Dependencies: immutable original bytes, creation and database.
    private func claimOriginal(task: ExpectedTask, database: DatabaseBridge) -> Bool {
        guard !used else { return false }
        used = true
        return self.database === database && task.id == originalTaskID
            && task.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8)
            && Data(task.text.utf8) == originalText
            && Int64(task.createdAt.timeIntervalSince1970) == originalCreatedAt
    }
}

/// One-use original authored intent, not plan mutation or a verifier result.
/// No persistence/recovery from old task text is provided.
package struct OriginalStrategyReplanConsent: Sendable {
    package let witness: OriginalStrategyReplanTaskWitness
    package let taskID: UUID
    package let nonce: UUID
    fileprivate init(witness: OriginalStrategyReplanTaskWitness, taskID: UUID) {
        self.witness = witness
        self.taskID = taskID
        self.nonce = UUID()
    }
}

/// Belongs to the explicit expected-task store, never a global human flag.
@MainActor
package final class OriginalStrategyReplanConsentRegistry {
    private struct Entry {
        let database: DatabaseBridge
        let witness: OriginalStrategyReplanTaskWitness
    }
    private var pending: [UUID: Entry] = [:]

    package init() {}

    /// - Input: before-clear capture and same newly persisted task.
    /// - Output: true only for a fresh retained exact binding.
    /// - What: no synthesized capture from stored text or replaced owner.
    /// - Dependencies: one-use bind and explicit owning DB.
    package func register(_ capture: OriginalStrategyReplanCapture, task: ExpectedTask, database: DatabaseBridge) -> Bool {
        guard pending[task.id] == nil else { return false }
        do {
            guard let witness = try capture.bind(task: task, database: database) else { return false }
            // Active directives are bounded; never retain unlimited historical authority.
            guard pending.count < 128 else { return false }
            pending[task.id] = .init(database: database, witness: witness)
            return true
        } catch {
            return false
        }
    }

    /// - Input: genuine before-clear capture, exact new task and owning database.
    /// - Output: true only after the exact pending row and original witness commit together.
    /// - What: no ignored/re-written INSERT can create a cache item or clear the user's genuine draft.
    /// - Dependencies: one-use atomic physical insertion and retained registry.
    package func insertAndRegister(_ capture: OriginalStrategyReplanCapture, task: ExpectedTask, database: DatabaseBridge) -> Bool {
        guard pending[task.id] == nil, pending.count < 128 else { return false }
        do {
            guard let witness = try capture.insertAndBind(task: task, database: database) else { return false }
            pending[task.id] = .init(database: database, witness: witness)
            return true
        } catch {
            AppLog.reportFailure("Insert original strategy directive", error: error)
            return false
        }
    }

    /// - Input: actual same owned running expected task before independent work.
    /// - Output: its original one-use consent receipt, or nil, permanently retired.
    /// - What: no retry after stale/foreign owner or second claim; receipt is not plan application permission alone.
    /// - Dependencies: exact current persisted task and one-use registry removal.
    package func consume(task: ExpectedTask, owner: ExpectedTaskChildOwner,
        database: DatabaseBridge) -> OriginalStrategyReplanConsent? {
        guard let entry = pending.removeValue(forKey: task.id), entry.database === database else { return nil }
        do {
            guard try database.db.isOriginalStrategyReplanTaskCurrent(entry.witness, owner: owner, task: task)
            else { return nil }
            return .init(witness: entry.witness, taskID: task.id)
        } catch {
            return nil
        }
    }

    /// - Input: completed/cancelled task ID.
    /// - Output: none.
    /// - What: retire unavailable pending original consent rather than keeping it in history.
    /// - Dependencies: same in-memory registry.
    package func retire(taskID: UUID) {
        pending.removeValue(forKey: taskID)
    }
}
