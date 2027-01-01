import Foundation
import SQLite
import MyCoderCore

/// Original expected-task row bound only by the host's earlier composer
/// capture. This is a denial-only identity, never a model or plan write.
package struct OriginalStrategyReplanTaskWitness: Sendable {
    fileprivate let owner: ExpectedTaskChildOwner
    fileprivate let rowID: Int64
}

extension DatabaseManager {
    /// - Input: original visible saved scope/witness before draft clearing and before task INSERT.
    /// - Output: exact saved provider/model route or refusal.
    /// - What: never borrow a later selected or changed route.
    /// - Dependencies: same prepared connection, composer witness and byte-exact saved route.
    package func captureOriginalStrategyReplanRoute(scope: OrdinaryStoredHistoryScope,
        persisted: ComposerLaunchStorageWitness, newTaskID: UUID) throws -> ExpectedTaskOwnerRoute {
        try lifecycleLock.withLock {
            guard let connection = db else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            var result: ExpectedTaskOwnerRoute?
            try connection.transaction(.deferred) {
                guard try connection.scalar("SELECT count(*) FROM main.expected_tasks WHERE id=? COLLATE BINARY", newTaskID.uuidString) as? Int64 == 0 else { return }
                result = try originalStrategyReplanRoute(scope: scope, persisted: persisted, on: connection)
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            return result
        }
    }

    /// - Input: exact original route and actual persisted pending user task immediately after insertion.
    /// - Output: opaque same-task row witness.
    /// - What: no generated worker response, copied task or route replacement can create a consent identity.
    /// - Dependencies: immutable composer witness and complete task image.
    package func bindOriginalStrategyReplanTask(scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
        route: ExpectedTaskOwnerRoute, task: ExpectedTask) throws -> OriginalStrategyReplanTaskWitness {
        try lifecycleLock.withLock {
            guard let connection = db else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            var result: OriginalStrategyReplanTaskWitness?
            try connection.transaction(.deferred) {
                result = try originalStrategyPendingWitness(scope: scope, persisted: persisted, route: route,
                    task: task, on: connection)
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            return result
        }
    }

    /// - Input: actual before-clear original owner/route and same not-yet-inserted pending directive.
    /// - Output: exact newly committed physical pending task witness or refusal (including ignored/rewritten INSERT).
    /// - What: keep the user's draft and cache untouched when no exact original row was durably saved.
    /// - Dependencies: existing task INSERT and exact same immediate transaction readback.
    package func insertOriginalStrategyReplanTask(scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
        route: ExpectedTaskOwnerRoute, task: ExpectedTask) throws -> OriginalStrategyReplanTaskWitness {
        try lifecycleLock.withLock {
            guard let connection = db else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            var result: OriginalStrategyReplanTaskWitness?
            try connection.transaction(.immediate) {
                guard task.status == .pending, task.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8),
                      task.files.isEmpty, task.images.isEmpty, StrategyExplicitReplanIntent.matches(task.text),
                      try originalStrategyReplanRoute(scope: scope, persisted: persisted, on: connection) == route,
                      try connection.scalar("SELECT count(*) FROM main.expected_tasks WHERE id=? COLLATE BINARY", task.id.uuidString) as? Int64 == 0
                else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                try insertExpectedTask(task)
                guard connection.changes == 1 else { throw OrdinaryStoredHistoryReadError.invalidOwner }
                result = try originalStrategyPendingWitness(scope: scope, persisted: persisted, route: route,
                    task: task, on: connection)
            }
            guard let result else { throw OrdinaryStoredHistoryReadError.invalidOwner }
            return result
        }
    }

    /// - Input: same exact original pending task and retained SQLite transaction.
    /// - Output: opaque matching physical image after actual INSERT or refusal.
    /// - What: no cache-only evidence, trigger alterations, or route replacement can be adopted.
    /// - Dependencies: immutable composer witness and full expected-task CAS image.
    private func originalStrategyPendingWitness(scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
        route: ExpectedTaskOwnerRoute, task: ExpectedTask, on connection: Connection) throws -> OriginalStrategyReplanTaskWitness {
        guard task.status == .pending, task.sessionID.utf8.elementsEqual(scope.owner.sessionID.utf8),
              task.files.isEmpty, task.images.isEmpty, StrategyExplicitReplanIntent.matches(task.text),
              try originalStrategyReplanRoute(scope: scope, persisted: persisted, on: connection) == route,
              try matchesExpectedTaskCASImage(task, on: connection)
        else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        let owner = ExpectedTaskChildOwner(scope: scope, persisted: persisted, taskID: task.id,
            authoredText: task.text, createdAtSeconds: Int64(task.createdAt.timeIntervalSince1970), route: route)
        return .init(owner: owner, rowID: try originalStrategyTaskRow(owner, on: connection))
    }

    /// - Input: retained task witness and exact active worker owner/snapshot.
    /// - Output: true only for the same originally captured saved task.
    /// - What: no plan mutation authority from a changed, retired or foreign task.
    /// - Dependencies: physical owner and complete task CAS.
    package func isOriginalStrategyReplanTaskCurrent(_ witness: OriginalStrategyReplanTaskWitness,
        owner: ExpectedTaskChildOwner, task: ExpectedTask) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            let prior = witness.owner
            guard task.status == .runningParallel, task.id == prior.taskID,
                  owner.taskID == prior.taskID, owner.scope.owner == prior.scope.owner,
                  owner.scope.storage == prior.scope.storage, owner.persisted == prior.persisted,
                  owner.createdAtSeconds == prior.createdAtSeconds, owner.route == prior.route,
                  owner.authoredText.utf8.elementsEqual(prior.authoredText.utf8),
                  task.text.utf8.elementsEqual(prior.authoredText.utf8),
                  task.sessionID.utf8.elementsEqual(prior.scope.owner.sessionID.utf8),
                  Int64(task.createdAt.timeIntervalSince1970) == prior.createdAtSeconds,
                  task.files.isEmpty, task.images.isEmpty
            else { return false }
            var current = false
            try connection.transaction(.deferred) {
                let routeCurrent = try originalStrategyReplanRoute(scope: prior.scope, persisted: prior.persisted, on: connection)
                let rowID = try originalStrategyTaskRow(prior, on: connection)
                let imageMatches = try matchesExpectedTaskCASImage(task, on: connection)
                current = routeCurrent == prior.route && rowID == witness.rowID && imageMatches
            }
            return current && !Task.isCancelled
        }
    }

    /// - Input: retained original human task identity, exact captured base owner and physical task row.
    /// - Output: true only while original owner, model route and requested active/terminal phase remain identical.
    /// - What: independently bind the original consent to pre-search base and revalidate it at graph acceptance.
    /// - Dependencies: original composer storage, exact physical task and saved route.
    func matchesOriginalStrategyReplanWitness(_ witness: OriginalStrategyReplanTaskWitness,
        owner: ExpectedTaskChildOwner, taskRow: Int64, phase: ExpectedTask.Status, on connection: Connection) throws -> Bool {
        let prior = witness.owner
        guard [.runningParallel, .done].contains(phase), witness.rowID == taskRow,
              owner.taskID == prior.taskID, owner.scope.owner == prior.scope.owner,
              owner.scope.storage == prior.scope.storage, owner.persisted == prior.persisted,
              owner.createdAtSeconds == prior.createdAtSeconds, owner.route == prior.route,
              owner.authoredText.utf8.elementsEqual(prior.authoredText.utf8),
              StrategyExplicitReplanIntent.matches(prior.authoredText)
        else { return false }
        let route = try originalStrategyReplanRoute(scope: prior.scope, persisted: prior.persisted, on: connection)
        let rowID = try originalStrategyTaskRow(prior, on: connection)
        let phaseRoute = try readExpectedTaskOwnerRoute(connection, owner: prior.scope.owner,
            taskID: prior.taskID, authoredText: prior.authoredText, status: phase)
        return route == prior.route && rowID == taskRow && phaseRoute == prior.route && !Task.isCancelled
    }

    /// - Input: retained prepared DB and original composer scope.
    /// - Output: identical active registered project and exact saved route.
    /// - What: refusal for standalone, replaced parent, invalid UTF-8 or unset route.
    /// - Dependencies: same-connection saved owner and strict raw BLOBs.
    private func originalStrategyReplanRoute(scope: OrdinaryStoredHistoryScope, persisted: ComposerLaunchStorageWitness,
        on connection: Connection) throws -> ExpectedTaskOwnerRoute? {
        let owner = scope.owner
        guard !Task.isCancelled, owner.storedDirectory.hasPrefix("/"), owner.storedDirectory != "/",
              owner.storedDirectory.utf8.elementsEqual(owner.storedProjectID.utf8),
              localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage,
              try matchesComposerLaunchStorage(persisted, owner: owner, on: connection)
        else { return nil }
        let query = try connection.prepare("""
            SELECT CAST(s.provider_id AS BLOB),CAST(s.model_id AS BLOB)
            FROM main.sessions s JOIN main.projects p ON p.id=s.project_id COLLATE BINARY
            WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
              AND p.path=s.directory COLLATE BINARY AND p.archived_at IS NULL AND s.is_archived=0
              AND s.parent_session_id IS NULL AND s.subagent_status IS NULL
              AND typeof(s.provider_id)='text' AND typeof(s.model_id)='text'
              AND length(CAST(s.provider_id AS BLOB)) BETWEEN 1 AND 4096
              AND length(CAST(s.model_id AS BLOB)) BETWEEN 1 AND 4096 LIMIT 2
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory)
        guard let row = try query.failableNext(), row.count == 2,
              let provider = originalReplanText(row[0]), let model = originalReplanText(row[1]),
              try query.failableNext() == nil else { return nil }
        return .init(providerID: provider, modelID: model)
    }

    /// - Input: actual SQLite route cell.
    /// - Output: exact nonempty decomposed UTF-8 text.
    /// - What: reject NUL, lossy decoding and whitespace aliases.
    /// - Dependencies: SQLite Blob.
    private func originalReplanText(_ cell: Binding?) -> String? {
        guard let blob = cell as? Blob, !blob.bytes.contains(0),
              let value = String(bytes: blob.bytes, encoding: .utf8), !value.isEmpty,
              value.utf8.elementsEqual(blob.bytes),
              value.utf8.elementsEqual(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        else { return nil }
        return value
    }

    /// - Input: exact original authored task owner.
    /// - Output: current physical task rowid or refusal.
    /// - What: compare bytes without normalized text or another task.
    /// - Dependencies: SQLite indexed binary lookup.
    private func originalStrategyTaskRow(_ owner: ExpectedTaskChildOwner, on connection: Connection) throws -> Int64 {
        let query = try connection.prepare("""
            SELECT rowid FROM main.expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND typeof(text)='text' AND CAST(text AS BLOB)=? AND created_at=? LIMIT 2
            """, owner.taskID.uuidString, owner.scope.owner.sessionID, Blob(bytes: Array(owner.authoredText.utf8)), owner.createdAtSeconds)
        guard let row = try query.failableNext(), row.count == 1, let id = row[0] as? Int64, id > 0,
              try query.failableNext() == nil else { throw OrdinaryStoredHistoryReadError.invalidOwner }
        return id
    }
}
