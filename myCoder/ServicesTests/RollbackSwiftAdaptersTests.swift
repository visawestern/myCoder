import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `RollbackSwiftAdapters.swift`: все четыре адаптера реального
/// окружения отката:
/// - `RollbackSnapshotRestorer`: проектная ветка (`ProjectSnapshotManager`
///   реально восстанавливает содержимое файла) и глобальный фолбэк
///   (`FileSnapshotManager.shared` — несуществующий снапшот →
///   `SnapshotError.snapshotNotFound`), включая фолбэк при неинициализируемом
///   projectPath (не директория);
/// - `RollbackTrashStore`: существующий файл копируется (возвращается путь,
///   файл на месте, байты совпадают), несуществующий → nil;
/// - `RollbackUndoMarker`: проектная ветка (`can_undo` обнуляется в проектной
///   БД — проверяем через `history`) и глобальная (`DatabaseManager.shared.exec`
///   UPDATE по глобальной тестовой БД; экранирование кавычки — инъекция
///   безопасна);
/// - `RollbackUndoLoader`: проектная ветка (реальная undo-запись через
///   `executeWithUndo` → ref со всеми полями, включая messageID), фолбэк при
///   неинициализируемом projectPath, `ref(from:)` (targetPath есть/nil),
///   `ref(globalRow:)` (совпадение session, дефолты operation/timestamp,
///   несовпадение session, отсутствующие ключи).
///
/// Проектная изоляция: temp-проект (`ProjectDatabaseManager` держит БД внутри
/// проекта) + `evictProject` — реальный home пользователя не трогаем.
/// Глобальная ветка `load` читает реальный home read-only (снапшотов тестовой
/// сессии там нет — проверяем только отсутствие падений), поэтому миры
/// глобальных строк покрываем чистым `ref(globalRow:)`.
@MainActor
@Suite("RollbackSwiftAdapters — адаптеры отката", .serialized)
struct RollbackSwiftAdaptersTests {

    private func makeProject(_ label: String = UUID().uuidString) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-rollback-\(label)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ProjectDatabaseManager.evictProject(projectPath: dir.path)
        return dir.path
    }

    /// Сид: сессия + файл + реальная undo-запись через снапшот.
    @discardableResult
    private func seedUndoEntry(project: String,
                               sessionId: String,
                               fileName: String = "file.txt",
                               content: String = "original",
                               messageId: String? = nil,
                               entryId: String = UUID().uuidString) throws -> (path: String, entryId: String, snapshotId: String) {
        let undo = try ProjectUndoManager(projectPath: project)
        try undo.db.insertSession(id: sessionId, title: "Rollback", directory: project)
        let file = (project as NSString).appendingPathComponent(fileName)
        try Data(content.utf8).write(to: URL(fileURLWithPath: file))
        try undo.executeWithUndo(operation: "write_file", filePath: file,
                                 sessionId: sessionId, messageId: messageId) {
            try Data("changed".utf8).write(to: URL(fileURLWithPath: file))
        }
        let entries = try undo.history(sessionId: sessionId)
        guard let entry = entries.first(where: { $0.id == entryId })
            ?? entries.first(where: { $0.targetPath == file }) else {
            throw RollbackAdaptersTestError.noEntrySeeded
        }
        return (file, entry.id, entry.snapshotId ?? "")
    }

    private enum RollbackAdaptersTestError: Error { case noEntrySeeded }

    // MARK: - RollbackSnapshotRestorer

    @Test("restorer: проектная ветка — файл реально восстановлен из снапшота")
    func restorerProjectBranch() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project) }
        let (file, _, snapshotId) = try seedUndoEntry(project: project, sessionId: "s1")
        // После executeWithUndo содержимое — «changed».
        #expect(try String(contentsOf: URL(fileURLWithPath: file), encoding: .utf8) == "changed")

        let restorer = RollbackSnapshotRestorer(projectPath: project)
        try restorer.restoreFromSnapshot(snapshotId: snapshotId)
        #expect(try String(contentsOf: URL(fileURLWithPath: file), encoding: .utf8) == "original",
                "проектный снапшот восстановлен")
    }

    @Test("restorer: несуществующий проект → глобальный фолбэк → snapshotNotFound")
    func restorerGlobalFallbackOnBadProject() throws {
        let restorer = RollbackSnapshotRestorer(
            projectPath: "/nonexistent/\(UUID().uuidString)")
        do {
            try restorer.restoreFromSnapshot(snapshotId: "no-such-snapshot")
            Issue.record("Expected snapshotNotFound from global fallback")
        } catch {
            #expect(error is SnapshotError, "фолбэк на общую БД: \(error)")
        }
    }

    @Test("restorer: projectPath == nil → глобальный фолбэк → snapshotNotFound")
    func restorerGlobalBranch() throws {
        let restorer = RollbackSnapshotRestorer(projectPath: nil)
        do {
            try restorer.restoreFromSnapshot(snapshotId: "definitely-missing-\(UUID().uuidString)")
            Issue.record("Expected snapshotNotFound")
        } catch {
            #expect(error is SnapshotError)
        }
    }

    // MARK: - RollbackTrashStore

    @Test("trashStore: существующий файл копирован — путь + байты")
    func trashStoreCopiesFile() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-rollback-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = RollbackTrashStore(homeDirectory: home)

        let file = home.appendingPathComponent("doomed.txt")
        try Data("trash me".utf8).write(to: file)
        let stored = try #require(try store.storeCopy(ofFileAt: file.path, scope: "rollback"))
        let data = try Data(contentsOf: URL(fileURLWithPath: stored))
        #expect(String(data: data, encoding: .utf8) == "trash me")
        #expect(URL(fileURLWithPath: stored).lastPathComponent.hasSuffix("doomed.txt"),
                "имя копии: UUID-оригинал")
        // Копия лежит в ~/.mycoder/deleted-backups/rollback-files/.
        #expect(stored.contains("deleted-backups"), "корзина: \(stored)")
    }

    @Test("trashStore: несуществующий файл — nil без исключения")
    func trashStoreMissingFile() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-rollback-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = RollbackTrashStore(homeDirectory: home)
        #expect(try store.storeCopy(
            ofFileAt: home.appendingPathComponent("nope.txt").path,
            scope: "rollback") == nil)
    }

    // MARK: - RollbackUndoMarker

    @Test("undoMarker: проектная ветка — can_undo обнулён в проектной БД")
    func undoMarkerProjectBranch() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project) }
        let (_, entryId, _) = try seedUndoEntry(project: project, sessionId: "s1")
        let undo = try ProjectUndoManager(projectPath: project)
        #expect(try undo.history(sessionId: "s1").first?.canUndo == true)

        try RollbackUndoMarker(projectPath: project).markUndoEntryUsed(id: entryId)
        #expect(try undo.history(sessionId: "s1").first?.canUndo == false,
                "запись помечена использованной")
    }

    @Test("undoMarker: глобальная ветка — UPDATE по общей БД без исключения")
    func undoMarkerGlobalBranch() throws {
        let marker = RollbackUndoMarker(projectPath: nil)
        // Случайного id в таблице нет — UPDATE меняет 0 строк и не бросает.
        try marker.markUndoEntryUsed(id: UUID().uuidString)
        // Экранирование кавычки: инъекция через id безопасна.
        try marker.markUndoEntryUsed(id: "x'; DROP TABLE undo_stack; --")
    }

    // MARK: - RollbackUndoLoader

    @Test("loader: проектная ветка — ref со всеми полями (incl. messageID)")
    func loaderProjectBranch() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project) }
        let (file, entryId, snapshotId) = try seedUndoEntry(
            project: project, sessionId: "s1",
            content: "v1", messageId: "msg-42")

        let refs = RollbackUndoLoader.load(
            sessionID: "s1", projectPath: project,
            homeDirectory: FileManager.default.temporaryDirectory)
        #expect(refs.count == 1)
        let ref = refs[0]
        #expect(ref.id == entryId)
        #expect(ref.path == file)
        #expect(ref.snapshotID == snapshotId)
        #expect(ref.actionType == "write_file")
        #expect(ref.canUndo == true)
        #expect(ref.createdAt > 0)
        #expect(ref.messageID == "msg-42", "привязка к сообщению модели")
    }

    @Test("loader: запись без targetPath отфильтрована; пустая сессия — пусто")
    func loaderFiltersNilPath() throws {
        let project = try makeProject()
        defer { try? FileManager.default.removeItem(atPath: project) }
        let undo = try ProjectUndoManager(projectPath: project)
        try undo.db.insertSession(id: "s-filter", title: "F", directory: project)
        try undo.db.insertUndoEntry(
            id: "no-path-entry", sessionId: "s-filter", actionType: "write_file",
            targetPath: nil, snapshotId: nil)

        let refs = RollbackUndoLoader.load(
            sessionID: "s-filter", projectPath: project,
            homeDirectory: FileManager.default.temporaryDirectory)
        #expect(refs.isEmpty, "запись без targetPath не попадает в план отката")

        // Другая сессия — своих записей нет.
        let foreign = RollbackUndoLoader.load(
            sessionID: "s-none", projectPath: project,
            homeDirectory: FileManager.default.temporaryDirectory)
        #expect(foreign.isEmpty)
    }

    @Test("loader: несуществующий проект → глобальный фолбэк без падения")
    func loaderGlobalFallback() throws {
        let refs = RollbackUndoLoader.load(
            sessionID: "global-sess-\(UUID().uuidString)",
            projectPath: "/nonexistent/\(UUID().uuidString)",
            homeDirectory: FileManager.default.temporaryDirectory)
        // Глобальная БД снапшотов тестовой сессии не содержит — пусто.
        #expect(refs.isEmpty)
    }

    @Test("ref(from:): полная запись → ref; nil path → nil")
    func refFromRecord() throws {
        let full = ProjectUndoEntryRecord(
            id: "e1", sessionId: "s1", actionType: "edit_file",
            targetPath: "/tmp/x.txt", snapshotId: "snap-1",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            canUndo: false, messageId: "m1")
        let ref = try #require(RollbackUndoLoader.ref(from: full))
        #expect(ref.id == "e1")
        #expect(ref.path == "/tmp/x.txt")
        #expect(ref.snapshotID == "snap-1")
        #expect(ref.actionType == "edit_file")
        #expect(ref.canUndo == false)
        #expect(ref.createdAt == 1_700_000_000)
        #expect(ref.messageID == "m1")

        let noPath = ProjectUndoEntryRecord(
            id: "e2", sessionId: "s1", actionType: "edit_file",
            targetPath: nil, snapshotId: nil,
            createdAt: Date(), canUndo: true)
        #expect(RollbackUndoLoader.ref(from: noPath) == nil)
    }

    /// Строка глобальной истории как в продакшене: `UndoRedoManager.listSnapshots`
    /// парсит metadata.json через `JSONSerialization` — числа там `NSNumber`
    /// (бриджятся в Double). Литеральный словарь с `Int` НЕ приводится — это
    /// зафиксировано тестом дефолтов.
    private func jsonRow(_ dict: [String: Any]) throws -> [String: Any] {
        let data = try JSONSerialization.data(withJSONObject: dict)
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }

    @Test("ref(globalRow:): session совпал — поля; дефолты op/timestamp")
    func refGlobalRowValid() throws {
        let ref = try #require(RollbackUndoLoader.ref(
            globalRow: try jsonRow([
                "snapshotId": "gs1",
                "filePath": "/tmp/global.txt",
                "sessionId": "gsess",
                "operation": "write_file",
                "timestamp": 1_700_000_500
            ]), sessionID: "gsess"))
        #expect(ref.id == "gs1")
        #expect(ref.snapshotID == "gs1", "id = snapshotId")
        #expect(ref.path == "/tmp/global.txt")
        #expect(ref.actionType == "write_file")
        #expect(ref.canUndo == true, "глобальные записи всегда доступны")
        #expect(ref.createdAt == 1_700_000_500)
        #expect(ref.messageID == nil)

        // Дефолты: нет operation/timestamp.
        let defaults = try #require(RollbackUndoLoader.ref(
            globalRow: [
                "snapshotId": "gs2",
                "filePath": "/tmp/g2.txt",
                "sessionId": "gsess"
            ], sessionID: "gsess"))
        #expect(defaults.actionType == "")
        #expect(defaults.createdAt == 0)
    }

    @Test("ref(globalRow:): чужая сессия и отсутствующие ключи — nil")
    func refGlobalRowInvalid() {
        let base: [String: Any] = [
            "snapshotId": "gs1",
            "filePath": "/tmp/global.txt",
            "sessionId": "gsess"
        ]
        #expect(RollbackUndoLoader.ref(globalRow: base, sessionID: "other") == nil,
                "несовпадение sessionId отсекает строку чужой сессии")
        #expect(RollbackUndoLoader.ref(
            globalRow: base.filter { $0.key != "snapshotId" },
            sessionID: "gsess") == nil)
        #expect(RollbackUndoLoader.ref(
            globalRow: base.filter { $0.key != "filePath" },
            sessionID: "gsess") == nil)
        #expect(RollbackUndoLoader.ref(
            globalRow: base.filter { $0.key != "sessionId" },
            sessionID: "gsess") == nil)
    }
}