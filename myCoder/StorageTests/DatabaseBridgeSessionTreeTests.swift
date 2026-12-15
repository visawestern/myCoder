import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage

/// The sidebar loads one project's chats in a single read and needs to know
/// which of them are sub-agent children of which chat. Children never become
/// top-level rows.
@MainActor
@Suite("DatabaseBridge — session tree", .serialized)
struct DatabaseBridgeSessionTreeTests {

    private func makeTempProjectDir() throws -> String {
        let dir = FileManager.default.temporaryDirectory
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
