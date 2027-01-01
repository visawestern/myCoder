import Foundation
import SQLite
import MyCoderCore

/// The saved route of one exact active expected task, not the visible composer's settings.
package struct ExpectedTaskOwnerRoute: Equatable, Sendable {
    package let providerID: String
    package let modelID: String

    package init(providerID: String, modelID: String) {
        self.providerID = providerID
        self.modelID = modelID
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.providerID.utf8.elementsEqual(rhs.providerID.utf8)
            && lhs.modelID.utf8.elementsEqual(rhs.modelID.utf8)
    }
}

extension DatabaseManager {
    /// - Input: original persisted scope, task ID/text and required current status.
    /// - Output: saved provider/model or nil for a missing/changed/terminal task or unset route.
    /// - What: one indexed read, bound to the exact task and its parent; no fallback to selected UI.
    /// - Dependencies: lifecycleLock, localCommandStorageStamp, SQLite BINARY keys.
    package func expectedTaskOwnerRoute(scope: OrdinaryStoredHistoryScope, taskID: UUID,
        authoredText: String, status: ExpectedTask.Status) throws -> ExpectedTaskOwnerRoute? {
        guard !Task.isCancelled, !ExpectedTaskStatusLogic.isTerminal(status) else { return nil }
        return try lifecycleLock.withLock {
            guard let connection = db else { return nil }
            var route: ExpectedTaskOwnerRoute?
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
                else { return }
                route = try readExpectedTaskOwnerRoute(connection, owner: scope.owner, taskID: taskID,
                    authoredText: authoredText, status: status)
            }
            guard !Task.isCancelled,
                  localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
            else { return nil }
            return route
        }
    }

    /// - Input: retained connection and exact task/session identity.
    /// - Output: byte-exact assigned provider/model, or nil if the active row is absent.
    /// - What: reject foreign, archived, child, cancelled or altered task evidence.
    /// - Dependencies: SQLite BINARY comparisons and bounded identifiers.
    func readExpectedTaskOwnerRoute(_ connection: Connection, owner: OrdinaryStoredHistoryOwner,
        taskID: UUID, authoredText: String, status: ExpectedTask.Status) throws -> ExpectedTaskOwnerRoute? {
        let query = try connection.prepare("""
            SELECT CAST(s.provider_id AS BLOB), CAST(s.model_id AS BLOB)
            FROM sessions s JOIN expected_tasks t ON t.session_id=s.id COLLATE BINARY
            WHERE s.id=? COLLATE BINARY AND s.project_id=? COLLATE BINARY AND s.directory=? COLLATE BINARY
              AND s.is_archived=0 AND s.parent_session_id IS NULL AND s.subagent_status IS NULL
              AND t.id=? COLLATE BINARY AND t.text=? COLLATE BINARY AND t.status=? COLLATE BINARY
              AND typeof(s.provider_id)='text' AND typeof(s.model_id)='text'
              AND length(CAST(s.provider_id AS BLOB)) BETWEEN 1 AND 4096
              AND length(CAST(s.model_id AS BLOB)) BETWEEN 1 AND 4096 LIMIT 2
            """, owner.sessionID, owner.storedProjectID, owner.storedDirectory, taskID.uuidString,
            authoredText, status.rawValue)
        guard let row = try query.failableNext(), row.count == 2,
              let provider = expectedTaskRouteText(row[0]), let model = expectedTaskRouteText(row[1]),
              try query.failableNext() == nil else { return nil }
        return .init(providerID: provider, modelID: model)
    }

    /// - Input: actual SQLite identity blob.
    /// - Output: original nonempty UTF-8 text or nil.
    /// - What: refuse lossy decoding, whitespace aliases or embedded NUL.
    /// - Dependencies: SQLite.Blob and Foundation String.
    private func expectedTaskRouteText(_ cell: Binding?) -> String? {
        guard let blob = cell as? Blob, !blob.bytes.contains(0),
              let value = String(bytes: blob.bytes, encoding: .utf8),
              !value.isEmpty, value.utf8.elementsEqual(blob.bytes),
              value.utf8.elementsEqual(value.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        else { return nil }
        return value
    }
}
