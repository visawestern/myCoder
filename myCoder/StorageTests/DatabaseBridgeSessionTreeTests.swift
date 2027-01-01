import Testing
import Foundation
import MyCoderStorageTestSupport
import Synchronization
@testable import MyCoderCore
@testable import MyCoderStorage

/// The sidebar loads one project's chats in a single read and needs to know
/// which of them are sub-agent children of which chat. Children never become
/// top-level rows.
@MainActor
@Suite("DatabaseBridge — session tree", .serialized)
struct DatabaseBridgeSessionTreeTests {

    private func makeTempProjectDir() throws -> String {
        let dir = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("mimo-tree-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.path
    }

    @Test("Корни и дочерние субагенты разделяются одним чтением")
    func splitsRootsAndChildren() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }

        let bridge = DatabaseBridge()
        let parentID = "parent-\(UUID().uuidString)"
        bridge.createSession(id: parentID, projectId: projectPath, title: "Parent", directory: projectPath)
        let child = bridge.createSubagentSession(
            parentSessionID: parentID,
            projectKey: projectPath,
            directory: projectPath,
            title: "Child"
        )

        let tree = bridge.loadSessionTree(projectId: projectPath)
        #expect(tree.roots.map(\.id) == [parentID])
        #expect(tree.childrenByParentID[parentID]?.map(\.id) == [child.id])
        // Ни один ребёнок не стал корнем.
        #expect(!tree.roots.contains { $0.parentSessionID != nil })
    }

    @Test("One project list read retains the mounted sidebar tree without including a different project")
    func readsOnlyRequestedProjectTree() throws {
        let home = TestDatabaseScratch.runnerRoot.appendingPathComponent(UUID().uuidString)
        let project = ChatSession.normalizedPath(home.appendingPathComponent("owner").path)
        let foreign = ChatSession.normalizedPath(home.appendingPathComponent("foreign").path)
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        try bridge.db.insertSession(id: "root", projectId: project, title: "Root", directory: project)
        try bridge.db.insertSession(id: "child", projectId: project, title: "Child",
                                    directory: project, parentSessionId: "root")
        try bridge.db.insertSession(id: "orphan", projectId: project, title: "Orphan",
                                    directory: project, parentSessionId: "absent")
        try bridge.db.insertSession(id: "empty-parent", projectId: project, title: "Older root",
                                    directory: project, parentSessionId: "")
        try bridge.db.insertSession(id: "foreign", projectId: foreign, title: "Foreign", directory: foreign)

        let connection = try #require(bridge.db.db)
        let projectReads = ProjectListReadCounter()
        connection.trace(projectReads.record)
        defer { connection.trace(nil) }

        let tree = try #require(bridge.readProjectSessionTree(projectId: project))
        #expect(projectReads.value == 1)
        #expect(Set(tree.roots.map(\.id)) == ["root", "empty-parent"])
        #expect(tree.roots.filter { $0.parentSessionID == nil }.map(\.id) == ["root"])
        #expect(tree.childrenByParentID["root"]?.map(\.id) == ["child"])
        #expect(tree.childrenByParentID["absent"]?.map(\.id) == ["orphan"])
    }

    @Test("Проект без субагентов даёт пустой словарь детей")
    func projectWithoutChildren() throws {
        let projectPath = try makeTempProjectDir()
        defer { try? FileManager.default.removeItem(atPath: projectPath) }

        let bridge = DatabaseBridge()
        let id = "solo-\(UUID().uuidString)"
        bridge.createSession(id: id, projectId: projectPath, title: "Solo", directory: projectPath)

        let tree = bridge.loadSessionTree(projectId: projectPath)
        #expect(tree.roots.map(\.id) == [id])
        #expect(tree.childrenByParentID.isEmpty)
    }
}

/// SQLite may invoke the trace outside the test's main actor.
private final class ProjectListReadCounter: Sendable {
    private let count = Mutex(0)

    var value: Int { count.withLock { $0 } }

    func record(_ sql: String) {
        let query = sql.lowercased()
        if query.hasPrefix("select "), query.contains("from \"sessions\""),
           query.contains("where"), query.contains("order by"), query.contains("\"project_id\"") {
            count.withLock { $0 += 1 }
        }
    }
}
