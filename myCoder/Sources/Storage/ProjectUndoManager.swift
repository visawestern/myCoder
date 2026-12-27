import Foundation
import MyCoderCore

package enum ProjectUndoError: Error, LocalizedError, Equatable {
    case entryNotFound
    case entryAlreadyUsed
    case missingSnapshot

    package var errorDescription: String? {
        switch self {
        case .entryNotFound: return "Undo entry not found"
        case .entryAlreadyUsed: return "This action has already been undone"
        case .missingSnapshot: return "No file snapshot recorded for this action"
        }
    }
}

/// Per-project replacement for the legacy global `UndoRedoManager`. Every
/// operation's snapshot and undo-stack entry are scoped to the project's
/// namespace in the SINGLE global database (`~/.mycoder/mycoder.db`), and —
/// unlike the legacy "undo the single most recent action" API — any individual
/// entry can be rolled back independently of the others around it.
package final class ProjectUndoManager {
    package let db: ProjectDatabaseManager
    package let snapshotManager: ProjectSnapshotManager

    package init(projectPath: String) throws {
        self.db = try ProjectDatabaseManager.manager(forProjectPath: projectPath)
        self.snapshotManager = try ProjectSnapshotManager(projectPath: projectPath)
    }

    /// Runs `execute`, having first captured a snapshot of `filePath` so the
    /// change can be rolled back later. If `execute` throws, the orphaned
    /// snapshot is discarded and no undo entry is recorded.
    ///
    /// - Input: операция, путь файла, сессия, id сообщения модели (опц.).
    /// - Output: нет (throws при сбое снимка или самой правки).
    /// - What: снимок до правки; запись в стек undo — только после успеха.
    /// - Dependencies: `ProjectSnapshotManager`, `insertUndoEntry`.
    package func executeWithUndo(
        operation: String,
        filePath: String,
        sessionId: String,
        messageId: String? = nil,
        execute: () throws -> Void
    ) throws {
        try recordOperation(operation: operation, filePath: filePath, sessionId: sessionId, messageId: messageId,
                            writtenUTF8: nil, execute: execute)
    }

    /// - Input: authorised target and the exact text to write.
    /// - Output: a successful atomic write with an undo row, or the original error.
    /// - What: the bytes sent to disk and those used for journal comparison cannot differ by caller choice.
    /// - Dependencies: Foundation UTF-8 atomic write, project undo stack.
    package func writeUTF8WithUndo(_ text: String, operation: String, fileURL: URL,
                                   sessionId: String, messageId: String?) throws {
        try recordOperation(operation: operation, filePath: fileURL.path, sessionId: sessionId,
                            messageId: messageId, writtenUTF8: text) {
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
        }
    }

    /// - Input: scoped action, optional exact UTF-8 output and mutation.
    /// - Output: undo row only after the mutation succeeds.
    /// - What: reuse the pre-edit snapshot bytes without another file read.
    /// - Dependencies: ProjectSnapshotManager, PassiveRecordedFileChange.
    private func recordOperation(operation: String, filePath: String, sessionId: String, messageId: String?,
                                 writtenUTF8: String?, execute: () throws -> Void) throws {
        var originalBlob: String?
        let snapshotId = try snapshotManager.snapshotFile(at: filePath, operation: operation, sessionId: sessionId) { bytes in
            if writtenUTF8 != nil {
                originalBlob = PassiveRecordedFileChange.blobID(bytes)
            }
        }
        do {
            try execute()
        } catch {
            snapshotManager.deleteSnapshot(snapshotId: snapshotId)
            throw error
        }
        // Привязка к сообщению модели: откат диалога удаляет и правки этого
        // хода, не полагаясь на секундную точность времени.
        let metadata = PassiveRecordedFileChange.metadata(messageID: messageId,
            before: originalBlob, writtenUTF8: writtenUTF8)
        try db.insertUndoEntry(
            id: UUID().uuidString,
            sessionId: sessionId,
            actionType: operation,
            targetPath: filePath,
            snapshotId: snapshotId,
            metadata: metadata
        )
    }

    /// Rolls back the most recent still-usable action for `sessionId`
    /// (parity with the legacy "Undo Last File Change" menu command).
    @discardableResult
    /// - Input: `sessionId` — String
    /// - Output: Bool
    /// - What: Rolls back the most recent still-usable action for `sessionId` (parity with the legacy "Undo Last File Change" menu command).
    /// - Dependencies: нет
    package func undoMostRecent(sessionId: String) throws -> Bool {
        guard let entry = try db.getUndoStack(sessionId: sessionId, onlyUsable: true).first else {
            return false
        }
        try undoEntry(id: entry.id)
        return true
    }

    /// Undo-запись для сохранения чеклиста сессии: предыдущее содержимое
    /// таблиц todo — снимком данных, откат возвращает его обратно
    /// (файлового `todos.json` больше нет после §4, undo не должен
    /// зависеть от его существования).
    ///
    /// - Input: сессия, JSON предыдущих элементов (nil — чеклиста не было),
    ///   признак безпроектного чата (куда писать при откате).
    /// - Output: нет.
    /// - What: снимок данных + запись стека с метаданными режима.
    /// - Dependencies: `ProjectSnapshotManager`, `insertUndoEntry`
    package func recordTodoChange(sessionId: String, previousTodosJSON: Data?, projectless: Bool) throws {
        let targetPath = "todos:\(sessionId)" + (projectless ? ":projectless" : "")
        let snapshotId = try snapshotManager.snapshotData(
            previousTodosJSON, filePath: targetPath,
            operation: "todo_write", sessionId: sessionId)
        try db.insertUndoEntry(
            id: UUID().uuidString,
            sessionId: sessionId,
            actionType: "todo_write",
            targetPath: targetPath,
            snapshotId: snapshotId,
            metadata: nil
        )
    }

    /// Откат записи чеклиста: предыдущие элементы из снимка данных
    /// возвращаются в таблицы todo той же сессии.
    /// - Input: `entry` — ProjectUndoEntryRecord, `snapshotId` — String
    /// - Output: нет
    /// - What: Откат записи чеклиста: предыдущие элементы из снимка данных возвращаются в таблицы todo той же сессии.
    /// - Dependencies: `ProjectUndoEntryRecord`, `JSONSerialization.jsonObject`, `ProjectTodoStore.saveItems`
    private func undoTodoEntry(_ entry: ProjectUndoEntryRecord, snapshotId: String) throws {
        let data = try snapshotManager.restoreData(snapshotId: snapshotId)
        let items: [[String: Any]]
        if let data {
            // Битый снимок — ошибка отката, а не молча опустевший чеклист.
            items = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        } else {
            items = []
        }
        let projectless = entry.targetPath?.hasSuffix(":projectless") == true
        try ProjectTodoStore.saveItems(
            items,
            projectPath: snapshotManager.projectPath,
            sessionID: entry.sessionId,
            isProjectless: projectless
        )
        try db.markUndoEntryUsed(id: entry.id)
    }

    /// Rolls back exactly one specific action, regardless of how many newer
    /// actions have happened since — this is the point-in-time rollback the
    /// legacy "undo everything" stack could not do.
    /// - Input: `id` — String
    /// - Output: нет
    /// - What: Rolls back exactly one specific action, regardless of how many newer actions have happened since — this is the point-in-time rollback the legacy "undo everything" stack could not do.
    /// - Dependencies: `ProjectUndoError.entryNotFound`, `ProjectUndoError.entryAlreadyUsed`, `ProjectUndoError.missingSnapshot`
    package func undoEntry(id: String) throws {
        guard let entry = try db.getUndoEntry(id: id) else {
            throw ProjectUndoError.entryNotFound
        }
        guard entry.canUndo else {
            throw ProjectUndoError.entryAlreadyUsed
        }
        guard let snapshotId = entry.snapshotId else {
            throw ProjectUndoError.missingSnapshot
        }
        if entry.actionType == "todo_write" {
            try undoTodoEntry(entry, snapshotId: snapshotId)
            return
        }
        try snapshotManager.restoreFromSnapshot(snapshotId: snapshotId)
        try db.markUndoEntryUsed(id: id)
    }

    /// - Input: `sessionId`.
    /// - Output: записи стека undo сессии.
    /// - What: читает стек из базы.
    /// - Dependencies: `db.getUndoStack`.
    package func history(sessionId: String) throws -> [ProjectUndoEntryRecord] {
        try db.getUndoStack(sessionId: sessionId)
    }
}
