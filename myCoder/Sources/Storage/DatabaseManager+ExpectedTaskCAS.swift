import Foundation
import SQLite
import MyCoderCore

/// Checked expected-task parent status, exact old/next images and owning storage.
extension DatabaseManager {
    /// - Input: exact prior task image, intended mutation and optional captured physical parent.
    /// - Output: true only after one matching row committed and round-tripped.
    /// - What: a failed write, stale cache, or trigger rewrite cannot publish a successful task.
    /// - Dependencies: exact expected-task row image and same-transaction parent witness when supplied.
    package func compareAndUpdateExpectedTask(expected: ExpectedTask, replacement: ExpectedTask,
        owner: ExpectedTaskChildOwner? = nil) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { throw DatabaseError.notInitialized }
            var committed = false
            try connection.transaction(.immediate) {
                committed = try compareAndUpdateExpectedTask(expected: expected, replacement: replacement,
                    owner: owner, on: connection)
            }
            return committed
        }
    }

    /// - Input: caller's retained immediate transaction and exact old/new task images.
    /// - Output: exactly one updated and verified row, or false before mutation.
    /// - What: let queue human and task terminal settlement commit or roll back together.
    /// - Dependencies: exact row image and optional physical owner.
    func compareAndUpdateExpectedTask(expected: ExpectedTask, replacement: ExpectedTask,
        owner: ExpectedTaskChildOwner? = nil, on connection: Connection) throws -> Bool {
        guard expected.id == replacement.id, expected.sessionID.utf8.elementsEqual(replacement.sessionID.utf8),
              expected.text.utf8.elementsEqual(replacement.text.utf8),
              Int64(expected.createdAt.timeIntervalSince1970) == Int64(replacement.createdAt.timeIntervalSince1970),
              try matchesExpectedTaskCASImage(expected, on: connection),
              try matchesExpectedTaskCASOwner(owner, task: expected, on: connection),
              let originalRow = try expectedTaskCASRowID(expected, on: connection)
        else { return false }
        if ExpectedTaskStatusLogic.isTerminal(expected.status) {
            return try matchesExpectedTaskCASImage(replacement, on: connection)
        }
        let row = expectedTasks.filter(expectedTaskId == expected.id.uuidString
            && expectedTaskSessionId == expected.sessionID)
        let changed = try connection.run(row.update(
            expectedTaskStatus <- replacement.status.rawValue,
            expectedTaskDisposition <- replacement.disposition.rawValue,
            expectedTaskReason <- replacement.reason,
            expectedTaskTargetFiles <- Self.encodePaths(replacement.targetFiles),
            expectedTaskConflictFiles <- Self.encodePaths(replacement.conflictFiles),
            expectedTaskChildSessionId <- replacement.childSessionID,
            expectedTaskVerifySessionId <- replacement.verifySessionID,
            expectedTaskVerifyRequired <- replacement.verifyRequired,
            expectedTaskFinishedAt <- replacement.finishedAt.map { Int64($0.timeIntervalSince1970) },
            expectedTaskDeferTrigger <- replacement.deferTrigger?.rawValue))
        guard changed == 1, try expectedTaskCASRowID(replacement, on: connection) == originalRow,
              try matchesExpectedTaskCASImage(replacement, on: connection),
              try matchesExpectedTaskCASOwner(owner, task: replacement, on: connection)
        else { throw OrdinaryStoredHistoryReadError.invalidRecord }
        return true
    }

    /// - Input: complete committed task image and optional originating physical owner.
    /// - Output: true only while those exact values remain persisted.
    /// - What: suppress an old post-publication note if a synchronous observer replaced the task.
    /// - Dependencies: coherent read transaction and same exact comparison as the write.
    package func isExpectedTaskCASCurrent(_ task: ExpectedTask, owner: ExpectedTaskChildOwner? = nil) throws -> Bool {
        try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                guard try matchesExpectedTaskCASImage(task, on: connection) else { return }
                current = try matchesExpectedTaskCASOwner(owner, task: task, on: connection)
            }
            return current
        }
    }

    /// - Input: optional original physical parent and the expected task phase.
    /// - Output: unchanged owner/route or true for the existing unbound store path.
    /// - What: child CAS callers cannot update another task or recapture a visible owner.
    /// - Dependencies: composer storage witness, schema stamp and exact saved route.
    private func matchesExpectedTaskCASOwner(_ owner: ExpectedTaskChildOwner?, task: ExpectedTask,
                                             on connection: Connection) throws -> Bool {
        guard let owner else { return true }
        guard owner.taskID == task.id, owner.scope.owner.sessionID.utf8.elementsEqual(task.sessionID.utf8),
              owner.authoredText.utf8.elementsEqual(task.text.utf8),
              owner.createdAtSeconds == Int64(task.createdAt.timeIntervalSince1970),
              localCommandStorageStamp(on: connection, expectedGeneration: owner.scope.storage.generation) == owner.scope.storage,
              try matchesComposerLaunchStorage(owner.persisted, owner: owner.scope.owner, on: connection)
        else { return false }
        return try readExpectedTaskOwnerRoute(connection, owner: owner.scope.owner,
            taskID: task.id, authoredText: task.text, status: task.status) == owner.route
    }

    /// - Input: exact expected snapshot and the same physical connection.
    /// - Output: the complete persisted row is the same semantic image, without lossy JSON fallback.
    /// - What: do not overwrite status, evidence, attachment payload or owner changed by another store.
    /// - Dependencies: binary identity and strict mutable/payload comparison.
    func matchesExpectedTaskCASImage(_ task: ExpectedTask, on connection: Connection) throws -> Bool {
        guard try connection.scalar("""
            SELECT 1 FROM main.expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY
              AND typeof(id)='text' AND typeof(session_id)='text' AND typeof(text)='text'
              AND typeof(created_at)='integer' AND typeof(status)='text' AND typeof(disposition)='text'
              AND (reason IS NULL OR typeof(reason)='text') AND typeof(target_files)='text' AND typeof(conflict_files)='text'
              AND (child_session_id IS NULL OR typeof(child_session_id)='text')
              AND (verify_session_id IS NULL OR typeof(verify_session_id)='text')
              AND typeof(verify_required)='integer' AND verify_required IN (0,1)
              AND (finished_at IS NULL OR typeof(finished_at)='integer')
              AND (defer_trigger IS NULL OR typeof(defer_trigger)='text')
              AND typeof(files)='text' AND typeof(images)='text' LIMIT 1
            """, task.id.uuidString, task.sessionID) as? Int64 == 1 else { return false }
        let query = expectedTasks.filter(expectedTaskId == task.id.uuidString && expectedTaskSessionId == task.sessionID)
        let rows = try SQLiteSafeQuery.rows(connection.prepareRowIterator(query))
        guard rows.count == 1, let row = rows.first,
              (try row.get(expectedTaskId)).utf8.elementsEqual(task.id.uuidString.utf8),
              (try row.get(expectedTaskSessionId)).utf8.elementsEqual(task.sessionID.utf8),
              (try row.get(expectedTaskText)).utf8.elementsEqual(task.text.utf8),
              try row.get(expectedTaskCreatedAt) == Int64(task.createdAt.timeIntervalSince1970),
              try row.get(expectedTaskStatus) == task.status.rawValue,
              try row.get(expectedTaskDisposition) == task.disposition.rawValue,
              sameExpectedTaskText(try row.get(expectedTaskReason), task.reason),
              sameExpectedTaskText(try row.get(expectedTaskChildSessionId), task.childSessionID),
              sameExpectedTaskText(try row.get(expectedTaskVerifySessionId), task.verifySessionID),
              try row.get(expectedTaskVerifyRequired) == task.verifyRequired,
              try row.get(expectedTaskFinishedAt) == task.finishedAt.map({ Int64($0.timeIntervalSince1970) }),
              sameExpectedTaskText(try row.get(expectedTaskDeferTrigger), task.deferTrigger?.rawValue)
        else { return false }
        let targets = try row.get(expectedTaskTargetFiles)
        let conflicts = try row.get(expectedTaskConflictFiles)
        return expectedTaskPathsMatch(targets, task.targetFiles)
            && expectedTaskPathsMatch(conflicts, task.conflictFiles)
            && expectedTaskPayloadMatches(row, task: task)
    }

    /// - Input: exact task and retained connection.
    /// - Output: current physical task row ID.
    /// - What: reject delete/reinsert or rewrite side effects within the update transaction.
    /// - Dependencies: exact BINARY IDs.
    private func expectedTaskCASRowID(_ task: ExpectedTask, on connection: Connection) throws -> Int64? {
        let statement = try connection.prepare("""
            SELECT rowid FROM main.expected_tasks WHERE id=? COLLATE BINARY AND session_id=? COLLATE BINARY LIMIT 2
            """, task.id.uuidString, task.sessionID)
        guard let row = try statement.failableNext(), row.count == 1, let id = row[0] as? Int64,
              id > 0, try statement.failableNext() == nil else { return nil }
        return id
    }

    /// - Input: two nullable stored text fields.
    /// - Output: same presence and exact UTF-8 bytes.
    /// - What: nil and a changed string never authorize a stale row update.
    /// - Dependencies: Foundation String.
    private func sameExpectedTaskText(_ left: String?, _ right: String?) -> Bool {
        switch (left, right) {
        case (nil, nil): return true
        case let (a?, b?): return a.utf8.elementsEqual(b.utf8)
        default: return false
        }
    }

    /// - Input: stored JSON list and expected path set.
    /// - Output: strict same set of raw UTF-8 paths, no malformed empty fallback.
    /// - What: a foreign or changed target/conflict list cannot be overwritten by an older cache.
    /// - Dependencies: JSONDecoder and byte equality.
    private func expectedTaskPathsMatch(_ raw: String, _ paths: Set<String>) -> Bool {
        do {
            let decoded = try JSONDecoder().decode([String].self, from: Data(raw.utf8))
            let actual = Set(decoded.map { Data($0.utf8) })
            return actual.count == decoded.count && actual == Set(paths.map { Data($0.utf8) })
        } catch { return false }
    }
}
