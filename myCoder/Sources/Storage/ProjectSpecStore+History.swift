import Foundation
import SQLite
import MyCoderCore

private let shID = Expression<String>("id")
private let shProjectID = Expression<String>("project_id")
private let shEntityType = Expression<String>("entity_type")
private let shEntityID = Expression<String>("entity_id")
private let shAction = Expression<String>("action")
private let shPayload = Expression<String?>("payload")
private let shActor = Expression<String>("actor")
private let shCreatedAt = Expression<Int64>("created_at")

private let snsID = Expression<String>("id")
private let snsProjectID = Expression<String>("project_id")
private let snsNodeID = Expression<String>("node_id")
private let snsSessionID = Expression<String>("session_id")
private let snsState = Expression<String>("state")
private let snsCreatedAt = Expression<Int64>("created_at")
private let snsUpdatedAt = Expression<Int64>("updated_at")

/// История мастера ТЗ (только дописывается) и связи узлов декомпозиции с чатами.
extension ProjectSpecStore {

    private var specHistory: Table { Table("\(prefix)_spec_history") }
    private var specNodeSessions: Table { Table("\(prefix)_spec_node_sessions") }

    // MARK: History and node sessions

    /// - Input: запись истории.
    /// - Output: нет; бросает ошибку SQL.
    /// - What: дописывает запись; история не меняется и не удаляется.
    /// - Dependencies: `specHistory`, колонки `sh*`.
    package func appendHistory(_ entry: ProjectSpecHistoryEntry) throws {
        try db.run(specHistory.insert(
            shID <- entry.id,
            shProjectID <- entry.projectID,
            shEntityType <- entry.entityType,
            shEntityID <- entry.entityID,
            shAction <- entry.action,
            shPayload <- entry.payloadJSON,
            shActor <- entry.actor,
            shCreatedAt <- entry.createdAt
        ))
    }

    /// - Input: id проекта.
    /// - Output: записи истории по времени.
    /// - What: чтение истории мастера ТЗ.
    /// - Dependencies: `specHistory`, `SQLiteSafeQuery`.
    package func history(projectID: String) throws -> [ProjectSpecHistoryEntry] {
        let query = specHistory
            .filter(shProjectID == projectID)
            .order(shCreatedAt, shID)
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map { row in
            ProjectSpecHistoryEntry(
                id: row[shID],
                projectID: row[shProjectID],
                entityType: row[shEntityType],
                entityID: row[shEntityID],
                action: row[shAction],
                payloadJSON: row[shPayload],
                actor: row[shActor],
                createdAt: row[shCreatedAt]
            )
        }
    }

    /// - Input: связь узла с чатом.
    /// - Output: нет; бросает ошибку SQL.
    /// - What: обновляет состояние существующей связи или вставляет новую.
    /// - Dependencies: `specNodeSessions`, колонки `sns*`.
    package func linkNodeSession(_ link: ProjectSpecNodeSession) throws {
        if let existing = try db.pluck(
            specNodeSessions.filter(snsNodeID == link.nodeID && snsSessionID == link.sessionID)
        ) {
            try db.run(specNodeSessions.filter(snsID == existing[snsID]).update(
                snsState <- link.state,
                snsUpdatedAt <- link.updatedAt
            ))
        } else {
            try db.run(specNodeSessions.insert(
                snsID <- link.id,
                snsProjectID <- link.projectID,
                snsNodeID <- link.nodeID,
                snsSessionID <- link.sessionID,
                snsState <- link.state,
                snsCreatedAt <- link.createdAt,
                snsUpdatedAt <- link.updatedAt
            ))
        }
    }

    /// - Input: id узла, id чата, состояние и время.
    /// - Output: true, если строка изменилась.
    /// - What: меняет состояние связи узла с чатом.
    /// - Dependencies: `specNodeSessions`.
    @discardableResult
    package func updateNodeSessionState(nodeID: String,
                                sessionID: String,
                                state: String,
                                updatedAt: Int64) throws -> Bool {
        let changes = try db.run(
            specNodeSessions
                .filter(snsNodeID == nodeID && snsSessionID == sessionID)
                .update(snsState <- state, snsUpdatedAt <- updatedAt)
        )
        return changes > 0
    }

    /// - Input: id узла.
    /// - Output: связи узла с чатами по времени создания.
    /// - What: чтение связей.
    /// - Dependencies: `specNodeSessions`, `SQLiteSafeQuery`.
    package func nodeSessions(nodeID: String) throws -> [ProjectSpecNodeSession] {
        let query = specNodeSessions
            .filter(snsNodeID == nodeID)
            .order(snsCreatedAt, snsID)
        return try SQLiteSafeQuery.rows(db.prepareRowIterator(query)).map { row in
            ProjectSpecNodeSession(
                id: row[snsID],
                projectID: row[snsProjectID],
                nodeID: row[snsNodeID],
                sessionID: row[snsSessionID],
                state: row[snsState],
                createdAt: row[snsCreatedAt],
                updatedAt: row[snsUpdatedAt]
            )
        }
    }
}
