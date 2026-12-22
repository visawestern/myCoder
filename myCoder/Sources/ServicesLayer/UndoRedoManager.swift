import Foundation

import MyCoderCore
import MyCoderStorage
/// Менеджер снимков файлов для системы отката (Undo/Rollback)
/// Сохраняет копии файлов ДО каждого изменения, позволяет откатить
///
/// Своего состояния, кроме каталога снимков, нет (книга, п. 3.4): каждый
/// экземпляр с одним каталогом видит одни и те же снимки, поэтому общий
/// синглтон не нужен — код создаёт менеджер там, где он нужен.
package class FileSnapshotManager {

    private let fileManager = FileManager.default
    private let snapshotsBasePath: String

    /// `snapshotsBasePath` injectable for tests; production uses
    /// `~/.mycoder/snapshots` (the default).
    package init(snapshotsBasePath: String? = nil) {
        if let snapshotsBasePath {
            self.snapshotsBasePath = snapshotsBasePath
            try? FileManager.default.createDirectory(
                atPath: snapshotsBasePath,
                withIntermediateDirectories: true
            )
        } else {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let snapshotsDir = home.appendingPathComponent(".mycoder/snapshots")
            try? FileManager.default.createDirectory(at: snapshotsDir, withIntermediateDirectories: true)
            self.snapshotsBasePath = snapshotsDir.path
        }
    }
    
    /// Сохранить снимок файла перед изменением
    /// - Returns: ID снимка для последующего восстановления
    @discardableResult
    /// - Input: `path` — String, `operation` — String, `sessionId` — String
    /// - Output: String
    /// - What: Сохранить снимок файла перед изменением - Returns: ID снимка для последующего восстановления
    /// - Dependencies: `JSONSerialization.data`
    package func snapshotFile(at path: String, operation: String, sessionId: String) throws -> String {
        let snapshotId = "\(sessionId)_\(Date().timeIntervalSince1970)_\(UUID().uuidString.prefix(8))"
        let snapshotDir = "\(snapshotsBasePath)/\(snapshotId)"
        
        try fileManager.createDirectory(atPath: snapshotDir, withIntermediateDirectories: true)
        
        if fileManager.fileExists(atPath: path) {
            let content = try Data(contentsOf: URL(fileURLWithPath: path))
            try content.write(to: URL(fileURLWithPath: "\(snapshotDir)/original"))
            
            // Сохраняем метаданные
            let meta: [String: Any] = [
                "filePath": path,
                "operation": operation,
                "timestamp": Date().timeIntervalSince1970,
                "sessionId": sessionId,
                "fileSize": content.count
            ]
            let metaData = try JSONSerialization.data(withJSONObject: meta, options: .prettyPrinted)
            try metaData.write(to: URL(fileURLWithPath: "\(snapshotDir)/metadata.json"))
        }
        
        return snapshotId
    }
    
    /// Восстановить файл из снимка
    /// - Input: `snapshotId` — String
    /// - Output: нет
    /// - What: Восстановить файл из снимка
    /// - Dependencies: `SnapshotError.snapshotNotFound`, `JSONSerialization.jsonObject`, `SnapshotError.invalidMetadata`
    package func restoreFromSnapshot(snapshotId: String) throws {
        let snapshotDir = "\(snapshotsBasePath)/\(snapshotId)"
        let originalPath = "\(snapshotDir)/original"
        let metaPath = "\(snapshotDir)/metadata.json"
        
        guard fileManager.fileExists(atPath: originalPath),
              fileManager.fileExists(atPath: metaPath) else {
            throw SnapshotError.snapshotNotFound
        }
        
        // Читаем метаданные
        let metaData = try Data(contentsOf: URL(fileURLWithPath: metaPath))
        // Битый JSON обязан дать `invalidMetadata`, а не сырой Cocoa-код
        // (JSONSerialization бросает NSError), чтобы ошибка была понятной.
        let meta: [String: Any]
        do {
            guard let decoded = try JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
                throw SnapshotError.invalidMetadata
            }
            meta = decoded
        } catch {
            throw SnapshotError.invalidMetadata
        }
        guard let filePath = meta["filePath"] as? String else {
            throw SnapshotError.invalidMetadata
        }
        
        // Восстанавливаем файл
        let originalContent = try Data(contentsOf: URL(fileURLWithPath: originalPath))
        try originalContent.write(to: URL(fileURLWithPath: filePath), options: .atomic)
    }
    
    /// Удалить снимок (после успешного commit или по истечении срока)
    /// - Input: `snapshotId` — String
    /// - Output: нет
    /// - What: Удалить снимок (после успешного commit или по истечении срока)
    /// - Dependencies: нет
    package func deleteSnapshot(snapshotId: String) {
        let snapshotDir = "\(snapshotsBasePath)/\(snapshotId)"
        try? fileManager.removeItem(atPath: snapshotDir)
    }
    
    /// Очистить все снимки старше N дней
    /// - Input: `maxAgeDays` — Int
    /// - Output: нет
    /// - What: Очистить все снимки старше N дней
    /// - Dependencies: `TimeInterval`
    package func cleanOldSnapshots(maxAgeDays: Int = 7) {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: snapshotsBasePath) else { return }
        
        let cutoff = Date().addingTimeInterval(-TimeInterval(maxAgeDays * 86400))
        
        for item in contents {
            let itemPath = "\(snapshotsBasePath)/\(item)"
            guard let attrs = try? fileManager.attributesOfItem(atPath: itemPath),
                  let modDate = attrs[.modificationDate] as? Date,
                  modDate < cutoff else { continue }
            try? fileManager.removeItem(atPath: itemPath)
        }
    }
    
    /// Получить размер всех снимков
    /// - Input: нет
    /// - Output: UInt64
    /// - What: Получить размер всех снимков
    /// - Dependencies: `UInt64`
    package func snapshotsSizeBytes() -> UInt64 {
        Self.snapshotsSizeBytes(atPath: snapshotsBasePath)
    }

    /// - Input: explicit home for legacy snapshots.
    /// - Output: legacy snapshot byte total, or zero when the directory is absent.
    /// - What: inspects the explicitly owned home without creating a snapshot manager or directory.
    /// - Dependencies: MyCoderPaths, snapshotsSizeBytes(atPath:).
    package static func snapshotsSizeBytes(homeDirectory: URL) -> UInt64 {
        let path = MyCoderPaths.appDir(homeDirectory: homeDirectory)
            .appendingPathComponent("snapshots", isDirectory: true).path
        return snapshotsSizeBytes(atPath: path)
    }

    /// - Input: a legacy snapshot directory.
    /// - Output: the same on-disk byte total as the instance method.
    /// - What: reads existing metadata only; a missing directory or disappearing entry is harmless.
    /// - Dependencies: FileManager.
    private static func snapshotsSizeBytes(atPath path: String) -> UInt64 {
        let files = FileManager.default
        guard let contents = try? files.contentsOfDirectory(atPath: path) else { return 0 } // best-effort: an absent legacy directory contributes no bytes.
        var total: UInt64 = 0
        for item in contents {
            let itemPath = "\(path)/\(item)"
            guard let attrs = try? files.attributesOfItem(atPath: itemPath), // best-effort: a snapshot removed during the scan contributes no bytes.
                  let size = attrs[.size] as? UInt64 else { continue }
            total += size
        }
        return total
    }

    /// Получить список всех снимков с метаданными
    /// - Input: `sessionId` — String?
    /// - Output: [[String: Any]]
    /// - What: Получить список всех снимков с метаданными
    /// - Dependencies: `JSONSerialization.jsonObject`
    package func listSnapshots(sessionId: String? = nil) -> [[String: Any]] {
        guard let contents = try? fileManager.contentsOfDirectory(atPath: snapshotsBasePath) else { return [] }
        
        var snapshots: [[String: Any]] = []
        for item in contents {
            let metaPath = "\(snapshotsBasePath)/\(item)/metadata.json"
            guard let metaData = try? Data(contentsOf: URL(fileURLWithPath: metaPath)),
                  let meta = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else { continue }
            
            if let sessionId, meta["sessionId"] as? String != sessionId { continue }
            
            var entry = meta
            entry["snapshotId"] = item
            snapshots.append(entry)
        }
        return snapshots.sorted { ($0["timestamp"] as? Double ?? 0) > ($1["timestamp"] as? Double ?? 0) }
    }
}

/// Система Undo/Redo для операций с файлами
///
/// Состояние — в базе и каталоге снимков, у самого объекта его нет (книга,
/// п. 3.4), поэтому экземпляр создаётся по месту, без синглтона.
package class UndoRedoManager {

    private let db: DatabaseManager
    private let snapshotManager: FileSnapshotManager

    /// Инъецируемый инициализатор: прод использует общую базу и каталог по умолчанию,
    /// тесты — in-memory БД и scratch-каталог снимков (без ~/.mycoder).
    package init(db: DatabaseManager = .shared,
         snapshotManager: FileSnapshotManager = FileSnapshotManager()) {
        self.db = db
        self.snapshotManager = snapshotManager
    }

    /// Экранировать строку для безопасной интерполяции в SQL
    /// - Input: `value` — String
    /// - Output: String
    /// - What: Экранировать строку для безопасной интерполяции в SQL
    /// - Dependencies: нет
    private func sqlEscape(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "''")
    }
    
    /// Выполнить операцию с автоматическим snapshot + запись в undo stack
    /// - Input: `operation` — String, `filePath` — String, `sessionId` — String, `execute` — () throws -> Void
    /// - Output: нет
    /// - What: Выполнить операцию с автоматическим snapshot + запись в undo stack
    /// - Dependencies: `INSERT`, `OR`, `REPLACE`, `INTO`, `VALUES`
    package func executeWithUndo(
        operation: String,
        filePath: String,
        sessionId: String,
        execute: () throws -> Void
    ) throws {
        // 1. Сохраняем snapshot ДО изменения
        let snapshotId = try snapshotManager.snapshotFile(
            at: filePath,
            operation: operation,
            sessionId: sessionId
        )
        
        // 2. Выполняем операцию
        do {
            try execute()
        } catch {
            // Если операция провалилась — удаляем orphan snapshot
            snapshotManager.deleteSnapshot(snapshotId: snapshotId)
            throw error
        }
        
        // 3. Записываем в undo stack
        let undoId = UUID().uuidString
        let now = Int64(Date().timeIntervalSince1970)
        
        try db.exec("""
            INSERT OR REPLACE INTO undo_stack (id, session_id, action_type, target_path, snapshot_id, created_at, can_undo)
            VALUES ('\(sqlEscape(undoId))', '\(sqlEscape(sessionId))', '\(sqlEscape(operation))', '\(sqlEscape(filePath))', '\(sqlEscape(snapshotId))', \(now), 1)
        """)
    }
    
    /// Откатить последнюю операцию для сессии
    /// - Input: `sessionId` — String
    /// - Output: Bool
    /// - What: Откатить последнюю операцию для сессии
    /// - Dependencies: `UndoItem`, `SELECT`, `FROM`, `WHERE`, `AND`, `ORDER`
    package func undo(sessionId: String) throws -> Bool {
        // Ищем последнюю undo-запись для сессии
        struct UndoItem {
            package let undoId: String
            package let snapshotId: String
            package let filePath: String
        }
        
        let rows = try db.query("""
            SELECT id, snapshot_id, target_path FROM undo_stack
            WHERE session_id = '\(sqlEscape(sessionId))' AND can_undo = 1
            ORDER BY created_at DESC LIMIT 1
        """)
        guard let item = rows.compactMap({ row -> UndoItem? in
            guard row.count >= 3,
                  let undoId = row[0] as? String,
                  let snapshotId = row[1] as? String,
                  let filePath = row[2] as? String else { return nil }
            return UndoItem(undoId: undoId, snapshotId: snapshotId, filePath: filePath)
        }).first else { return false }
        
        // Восстанавливаем из snapshot
        try snapshotManager.restoreFromSnapshot(snapshotId: item.snapshotId)
        
        // Помечаем как отменённое (soft delete)
        try db.exec("UPDATE undo_stack SET can_undo = 0 WHERE id = '\(sqlEscape(item.undoId))'")
        
        return true
    }
    
    /// Получить историю изменений для сессии
    /// - Input: `sessionId` — String
    /// - Output: [[String: Any]]
    /// - What: Получить историю изменений для сессии
    /// - Dependencies: нет
    package func history(sessionId: String) -> [[String: Any]] {
        return snapshotManager.listSnapshots(sessionId: sessionId)
    }
    
    /// Очистить старые снимки (вызывается раз в день)
    /// - Input: нет
    /// - Output: нет
    /// - What: Очистить старые снимки (вызывается раз в день)
    /// - Dependencies: нет
    package func cleanUp() {
        snapshotManager.cleanOldSnapshots(maxAgeDays: 7)
    }
}

