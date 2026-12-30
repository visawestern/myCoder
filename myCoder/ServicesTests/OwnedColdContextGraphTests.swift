import Foundation
import SQLite
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderStorageTestSupport

@Suite("Scoped cold code graph reads")
struct OwnedColdContextGraphTests {
    @Test("A real file index without a graph reaches both planner and compiler without DDL")
    func missingGraphDoesNotInvalidateScope() throws {
        let scratch = try TestDatabaseScratch.directory("owned-cold-graph")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let sqlite = scratch.appendingPathComponent("contexts.sqlite")
        let db = DatabaseManager(preparingAt: sqlite)
        defer { db.disconnectForReset() }
        let root = scratch.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let code = "func anchor() {}\nfunc reloadAnchor() { anchor() }\n"
        let data = Data(code.utf8)
        try data.write(to: root.appendingPathComponent("Store.swift"))
        let record = FileIndexRecord(path: "Store.swift", hash: ProjectFileScanner.hash(of: data),
                                     size: data.count, lastModified: 0,
                                     language: "swift", searchableText: code)
        let missing = FileIndexRecord(path: "Missing.swift", hash: "old", size: 4,
                                      lastModified: 0, language: "swift", searchableText: "gone")
        let chat = "graph-owner"
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: chat, projectId: root.path, title: "Cold graph", directory: root.path)
        ProjectFileIndexStore.save(projectPath: root.path, records: [record, missing], database: db)
        let generation = try #require(db.startupReadReceipt)
        let before = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root.path,
                                                     expectedGeneration: generation)
        let scope = try db.prepareDirectProjectMemory(before: before)
        let records = ProjectFileIndexStore.loadExisting(projectPath: root.path, database: db)
        #expect(Set(records.map(\.path)) == ["Store.swift", "Missing.swift"])
        let observer = try Connection(sqlite.path, readonly: true)
        let schema = scope.storage.schemaVersion
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == schema)
        #expect(try db.existingDirectContextCodeIndex(scope) == nil)
        let read = TurnContextGraphRead.owned(database: db, scope: scope)
        let board = ContextBoardBuilder.build(projectPath: root.path, records: records)
        let planned = TurnContextPlanningService.buildContext(
            message: "reloadAnchor Store", board: board, memories: [], records: records,
            priorTurns: [], ledger: nil, focusFiles: [], skillsRoot: scratch.appendingPathComponent("NoSkills"),
            graphRead: read)
        #expect(planned.graphContext.contains("Store.swift"))
        #expect(!planned.graphContext.contains("Missing.swift"))
        let compiled = SendContextPreparationLogic.prepare(message: "reloadAnchor Store", records: records,
            projectPath: root.path, isEnabled: true, board: board, graphRead: read, language: .english)
        let graph = try #require(compiled.pack?.sections.first(where: { $0.title == ContextSection.codeGraphTitle }))
        #expect(graph.body.contains("Code graph is missing or stale."))
        #expect(graph.body.contains("- file Store.swift"))
        #expect(!graph.body.contains("Missing.swift"))
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == schema)
        for base in ["code_files", "code_symbols", "code_edges"] {
            let table = ProjectTableNamespace.tableName(projectID: root.path, base: base)
            #expect(try observer.scalar("SELECT 1 FROM sqlite_master WHERE name = ?", table) == nil)
        }
        #expect(try db.existingDirectContextCodeIndex(scope) == nil)
        #expect(try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root.path,
                                               expectedGeneration: generation).storage == scope.storage)
        #expect(throws: OrdinaryStoredHistoryReadError.invalidOwner) {
            try TurnEvidence.graph(projectPath: root.path, query: "reloadAnchor", records: records,
                                   graphRead: .owned(database: db, scope: nil))
        }
    }

    @Test("A warm graph provides actual neighbors; changed files are never silently reindexed")
    func existingGraphIsFreshOrUnavailable() throws {
        let scratch = try TestDatabaseScratch.directory("owned-warm-graph")
        defer { TestDatabaseScratch.cleanup(scratch) }
        let file = scratch.appendingPathComponent("contexts.sqlite")
        let db = DatabaseManager(preparingAt: file)
        defer { db.disconnectForReset() }
        let root = scratch.appendingPathComponent("Project")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let url = root.appendingPathComponent("Store.swift")
        let code = "func anchor() {}\nfunc reloadAnchor() { anchor() }\n"
        let data = Data(code.utf8)
        try data.write(to: url)
        let record = FileIndexRecord(path: "Store.swift", hash: ProjectFileScanner.hash(of: data),
                                     size: data.count, lastModified: 0, language: "swift", searchableText: code)
        let chat = "warm-owner"
        try db.insertProject(id: root.path, name: "Synthetic", path: root.path)
        try db.insertSession(id: chat, projectId: root.path, title: "Warm graph", directory: root.path)
        let connection = try #require(db.db)
        let store = CodeIndexStore(db: connection, tablePrefix: ProjectTableNamespace.tablePrefix(projectID: root.path))
        try store.createSchemaUnlocked()
        let extraction = CodeIndexExtractor.extract(path: record.path, text: code, language: record.language)
        try store.write(extraction, hash: record.hash, size: record.size, mtime: record.lastModified)
        try store.replaceEdges(CodeGraphBuilder.build(files: [extraction]).filter { $0.confidence != .unresolved })
        ProjectFileIndexStore.save(projectPath: root.path, records: [record], database: db)
        let generation = try #require(db.startupReadReceipt)
        let before = try db.readOrdinaryHistoryScope(sessionID: chat, expectedDirectory: root.path,
                                                     expectedGeneration: generation)
        let scope = try db.prepareDirectProjectMemory(before: before)
        let observer = try Connection(file.path, readonly: true)
        let read = TurnContextGraphRead.owned(database: db, scope: scope)
        let graph = try TurnEvidence.graph(projectPath: root.path, query: "reloadAnchor", records: [record],
                                           language: .english, graphRead: read)
        #expect(graph.body.contains("reloadAnchor"))
        #expect(graph.body.contains("calls anchor"))
        #expect(!graph.body.contains("missing or stale"))
        let changed = Data("func anchor() {}\nfunc newerReloadAnchor() { anchor() }\n".utf8)
        try changed.write(to: url)
        let stale = try TurnEvidence.graph(projectPath: root.path, query: "reloadAnchor Store", records: [record],
                                           language: .english, graphRead: read)
        #expect(stale.body.contains("missing or stale"))
        #expect(stale.body.contains("- file Store.swift"))
        #expect(!stale.body.contains("calls anchor"))
        #expect(try store.fileState(path: record.path)?.hash == record.hash)
        #expect(try observer.scalar("PRAGMA schema_version") as? Int64 == scope.storage.schemaVersion)
    }
}
