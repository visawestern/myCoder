import Foundation
import SQLite
import MyCoderCore

/// Persistence for `ExpectedTask` rows in the program database. The rows are
/// children of a chat (cascade delete) and survive relaunches: an in-flight
/// task is marked `interrupted` on load and re-assessed by the orchestrator.
extension DatabaseManager {

    /// - Input: captured owner/stamp, original strategy directive and optional launched child.
    /// - Output: true only while the same persisted task and child remain active.
    /// - What: one bounded read transaction; no task payloads, route recapture, repair or action.
    /// - Dependencies: lifecycleLock, exact session owner and SQLite BINARY keys.
    package func isExpectedStrategySearchCurrent(scope: OrdinaryStoredHistoryScope, taskID: UUID,
                                                  authoredText: String, childID: String?) throws -> Bool {
        guard !Task.isCancelled, !authoredText.isEmpty, authoredText.utf8.count <= 65_536,
              childID.map({ !$0.isEmpty && !$0.utf8.contains(0) }) ?? true
        else { return false }
        return try lifecycleLock.withLock {
            guard let connection = db else { return false }
            var current = false
            try connection.transaction(.deferred) {
                guard localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
                else { return }
                try TaskGuidanceHumanSQL.requireOwner(scope.owner, connection: connection)
                let registered = try connection.scalar("""
                    SELECT count(*) FROM projects WHERE id = ? COLLATE BINARY
                       AND path = ? COLLATE BINARY AND archived_at IS NULL
                    """, scope.owner.storedProjectID, scope.owner.storedDirectory) as? Int64
                guard registered == 1 else { return }
                let active = try connection.scalar("""
                    SELECT count(*) FROM expected_tasks WHERE id = ? COLLATE BINARY
                        AND session_id = ? COLLATE BINARY AND text = ? COLLATE BINARY
                        AND status IN ('runningParallel','verifying')
                    """, taskID.uuidString, scope.owner.sessionID, authoredText) as? Int64
                guard active == 1 else { return }
                if let childID {
                    let child = try connection.scalar("""
                        SELECT count(*) FROM sessions WHERE id = ? COLLATE BINARY
                            AND parent_session_id = ? COLLATE BINARY AND project_id = ? COLLATE BINARY
                            AND directory = ? COLLATE BINARY AND subagent_status = 'running'
                        """, childID, scope.owner.sessionID, scope.owner.storedProjectID,
                        scope.owner.storedDirectory) as? Int64
                    guard child == 1 else { return }
                }
                current = true
            }
            return current && !Task.isCancelled
                && localCommandStorageStamp(on: connection, expectedGeneration: scope.storage.generation) == scope.storage
        }
    }

    // MARK: - Payload DTOs (FileInfo/ClipboardImage are not Codable)

    private struct FileInfoDTO: Codable {
        package let name: String
        package let type: String
        package let path: String?
    }

    private struct ClipboardImageDTO: Codable {
        package let base64: String
        package let mimeType: String
    }

    // MARK: - CRUD

    /// - Input: task
    /// - Output: none
    /// - What: inserts one row with JSON payloads
    /// - Dependencies: expectedTasks columns, encode helpers
    package func insertExpectedTask(_ task: ExpectedTask) throws {
        guard let db else { throw DatabaseError.notInitialized }
        try db.run(expectedTasks.insert(
            expectedTaskId <- task.id.uuidString,
            expectedTaskSessionId <- task.sessionID,
            expectedTaskText <- task.text,
            expectedTaskFiles <- Self.encodeFiles(task.files),
            expectedTaskImages <- Self.encodeImages(task.images),
            expectedTaskCreatedAt <- Int64(task.createdAt.timeIntervalSince1970),
            expectedTaskStatus <- task.status.rawValue,
            expectedTaskDisposition <- task.disposition.rawValue,
            expectedTaskReason <- task.reason,
            expectedTaskTargetFiles <- Self.encodePaths(task.targetFiles),
            expectedTaskConflictFiles <- Self.encodePaths(task.conflictFiles),
            expectedTaskChildSessionId <- task.childSessionID,
            expectedTaskVerifySessionId <- task.verifySessionID,
            expectedTaskVerifyRequired <- task.verifyRequired,
            expectedTaskFinishedAt <- task.finishedAt.map { Int64($0.timeIntervalSince1970) },
            expectedTaskDeferTrigger <- task.deferTrigger?.rawValue
        ))
    }

    /// - Input: task
    /// - Output: none
    /// - What: writes the mutable fields by id
    /// - Dependencies: expectedTasks
    package func updateExpectedTask(_ task: ExpectedTask) throws {
        guard let db else { return }
        let row = expectedTasks.filter(expectedTaskId == task.id.uuidString)
        try db.run(row.update(
            expectedTaskStatus <- task.status.rawValue,
            expectedTaskDisposition <- task.disposition.rawValue,
            expectedTaskReason <- task.reason,
            expectedTaskTargetFiles <- Self.encodePaths(task.targetFiles),
            expectedTaskConflictFiles <- Self.encodePaths(task.conflictFiles),
            expectedTaskChildSessionId <- task.childSessionID,
            expectedTaskVerifySessionId <- task.verifySessionID,
            expectedTaskVerifyRequired <- task.verifyRequired,
            expectedTaskFinishedAt <- task.finishedAt.map { Int64($0.timeIntervalSince1970) },
            expectedTaskDeferTrigger <- task.deferTrigger?.rawValue
        ))
    }

    /// - Input: exact persisted payload fields and retained immutable task attachments.
    /// - Output: exact file and image arrays, or false on changed/malformed values.
    /// - What: preserve original task data without canonical alias or malformed empty fallback.
    /// - Dependencies: existing JSON DTOs and exact ordered field comparison.
    func expectedTaskPayloadMatches(_ row: Row, task: ExpectedTask) -> Bool {
        do {
            let files = try JSONDecoder().decode([FileInfoDTO].self, from: Data((try row.get(expectedTaskFiles)).utf8))
            let images = try JSONDecoder().decode([ClipboardImageDTO].self, from: Data((try row.get(expectedTaskImages)).utf8))
            guard files.count == task.files.count, images.count == task.images.count else { return false }
            return zip(files, task.files).allSatisfy { saved, live in
                saved.name.utf8.elementsEqual(live.name.utf8) && saved.type == live.type.rawValue
                    && saved.path.map { Data($0.utf8) } == live.path.map { Data($0.utf8) }
            } && zip(images, task.images).allSatisfy { saved, live in
                saved.base64.utf8.elementsEqual(live.base64.utf8)
                    && saved.mimeType.utf8.elementsEqual(live.mimeType.utf8)
            }
        } catch { return false }
    }

    /// - Input: id
    /// - Output: none
    /// - What: removes one row
    /// - Dependencies: expectedTasks
    package func deleteExpectedTask(id: UUID) throws {
        guard let db else { return }
        try db.run(expectedTasks.filter(expectedTaskId == id.uuidString).delete())
    }

    /// - Input: sessionId
    /// - Output: tasks in creation order
    /// - What: one chat's rows
    /// - Dependencies: expectedTasks, expectedTask(from:)
    package func expectedTasks(sessionId: String) throws -> [ExpectedTask] {
        guard let db else { return [] }
        return try db.prepare(
            expectedTasks.filter(expectedTaskSessionId == sessionId)
                .order(expectedTaskCreatedAt)
        ).map(expectedTask(from:))
    }

    /// - Input: none
    /// - Output: every task
    /// - What: creation order across chats
    /// - Dependencies: expectedTasks, expectedTask(from:)
    package func allExpectedTasks() throws -> [ExpectedTask] {
        guard let db else { return [] }
        return try db.prepare(expectedTasks.order(expectedTaskCreatedAt))
            .map(expectedTask(from:))
    }

    /// An app quit leaves `assessing|runningParallel|verifying` rows behind;
    /// on the next launch they are `interrupted` until the orchestrator
    /// re-assesses them. One statement, no per-row loop.
    /// - Input: none
    /// - Output: none
    /// - What: assessing/running/verifying become interrupted after a crash
    /// - Dependencies: expectedTasks
    package func markInFlightExpectedTasksInterrupted() throws {
        guard let db else { return }
        let inFlight = expectedTaskStatus == ExpectedTask.Status.assessing.rawValue
            || expectedTaskStatus == ExpectedTask.Status.runningParallel.rawValue
            || expectedTaskStatus == ExpectedTask.Status.verifying.rawValue
        try db.run(
            expectedTasks.filter(inFlight)
                .update(expectedTaskStatus <- ExpectedTask.Status.interrupted.rawValue)
        )
    }

    // MARK: - Row mapping

    /// - Input: row
    /// - Output: ExpectedTask
    /// - What: decodes enums with fallbacks and JSON payloads
    /// - Dependencies: decode helpers
    private func expectedTask(from row: Row) -> ExpectedTask {
        ExpectedTask(
            id: UUID(uuidString: row[expectedTaskId]) ?? UUID(),
            sessionID: row[expectedTaskSessionId],
            text: row[expectedTaskText],
            files: Self.decodeFiles(row[expectedTaskFiles]),
            images: Self.decodeImages(row[expectedTaskImages]),
            createdAt: Date(timeIntervalSince1970: TimeInterval(row[expectedTaskCreatedAt])),
            status: ExpectedTask.Status(rawValue: row[expectedTaskStatus]) ?? .pending,
            disposition: ExpectedTask.Disposition(rawValue: row[expectedTaskDisposition]) ?? .none,
            reason: row[expectedTaskReason],
            targetFiles: Self.decodePaths(row[expectedTaskTargetFiles]),
            conflictFiles: Self.decodePaths(row[expectedTaskConflictFiles]),
            childSessionID: row[expectedTaskChildSessionId],
            verifySessionID: row[expectedTaskVerifySessionId],
            verifyRequired: row[expectedTaskVerifyRequired],
            finishedAt: row[expectedTaskFinishedAt].map {
                Date(timeIntervalSince1970: TimeInterval($0))
            },
            deferTrigger: row[expectedTaskDeferTrigger].flatMap { ExpectedTask.DeferTrigger(rawValue: $0) }
        )
    }

    // MARK: - JSON codecs

    /// - Input: files
    /// - Output: JSON
    /// - What: FileInfo DTO array
    /// - Dependencies: FileInfoDTO
    package static func encodeFiles(_ files: [FileInfo]) -> String {
        let dtos = files.map { FileInfoDTO(name: $0.name, type: $0.type.rawValue, path: $0.path) }
        return encodeJSON(dtos)
    }

    /// - Input: JSON
    /// - Output: files
    /// - What: never throws; bad JSON is empty
    /// - Dependencies: FileInfoDTO, FileType
    package static func decodeFiles(_ raw: String) -> [FileInfo] {
        decodeJSON([FileInfoDTO].self, from: raw)?.map {
            FileInfo(name: $0.name,
                     type: FileType(rawValue: $0.type) ?? .unknown,
                     path: $0.path)
        } ?? []
    }

    /// - Input: images
    /// - Output: JSON
    /// - What: base64 and mime type
    /// - Dependencies: ClipboardImageDTO
    package static func encodeImages(_ images: [ClipboardImage]) -> String {
        encodeJSON(images.map { ClipboardImageDTO(base64: $0.base64, mimeType: $0.mimeType) })
    }

    /// - Input: JSON
    /// - Output: images
    /// - What: never throws
    /// - Dependencies: ClipboardImageDTO
    package static func decodeImages(_ raw: String) -> [ClipboardImage] {
        decodeJSON([ClipboardImageDTO].self, from: raw)?.map {
            ClipboardImage(base64: $0.base64, mimeType: $0.mimeType)
        } ?? []
    }

    /// - Input: paths
    /// - Output: JSON sorted array
    /// - What: stable order
    /// - Dependencies: JSONEncoder
    package static func encodePaths(_ paths: Set<String>) -> String {
        encodeJSON(paths.sorted())
    }

    /// - Input: JSON
    /// - Output: set
    /// - What: bad JSON is empty
    /// - Dependencies: JSONDecoder
    package static func decodePaths(_ raw: String) -> Set<String> {
        Set(decodeJSON([String].self, from: raw) ?? [])
    }

    /// - Input: value
    /// - Output: JSON string
    /// - What: falls back to [] on failure
    /// - Dependencies: JSONEncoder
    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        guard let data = AppLog.attempt("Encode expected task field", { try JSONEncoder().encode(value) }),
              let text = String(data: data, encoding: .utf8) else { return "[]" }
        return text
    }

    /// - Input: type, raw
    /// - Output: decoded or nil
    /// - What: never throws
    /// - Dependencies: JSONDecoder
    private static func decodeJSON<T: Decodable>(_ type: T.Type, from raw: String) -> T? {
        guard let data = raw.data(using: .utf8) else { return nil }
        return AppLog.attempt("Decode expected task field \(T.self)") {
            try JSONDecoder().decode(type, from: data)
        }
    }
}
