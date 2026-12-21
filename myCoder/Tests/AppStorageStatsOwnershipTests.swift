import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderUI
import MyCoderTestSupport

@MainActor
@Suite("3.4 · статистика хранилища читает данные своего окна")
struct AppStorageStatsOwnershipTests {
    private func makeState(home: URL, project: URL) -> AppState {
        let state = AppState(defaults: TestDefaults("storage-stats-owner"),
                             databaseBridge: DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home))
        state.workspaces = [Workspace(id: "same-project", name: "Same folder", path: project.path)]
        return state
    }

    private func seed(home: URL, project: URL, active: Int, archived: Int, snapshotBytes: Int) throws {
        let db = try ProjectDatabaseManager.manager(forProjectPath: project.path, homeDirectory: home)
        for index in 0..<(active + archived) {
            let chat = "same-chat-\(index)"
            try db.insertSession(id: chat, title: "Scratch", directory: project.path)
            try db.insertMessage(id: "same-msg-\(index)", sessionId: chat, role: "user", content: "Scratch")
            if index >= active { try db.archiveSession(id: chat) }
        }
        let snapshots = MyCoderPaths.appDir(homeDirectory: home).appendingPathComponent("snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: snapshots, withIntermediateDirectories: true)
        try Data(repeating: 65, count: snapshotBytes).write(to: snapshots.appendingPathComponent("fixture"))
    }

    @Test func sharedProjectPathDoesNotShareCountsOrSnapshotBytes() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("storage-stats-owner-\(UUID().uuidString)", isDirectory: true)
        let homeA = root.appendingPathComponent("a", isDirectory: true)
        let homeB = root.appendingPathComponent("b", isDirectory: true)
        let homeEmpty = root.appendingPathComponent("empty", isDirectory: true)
        let project = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        defer {
            for home in [homeA, homeB, homeEmpty] {
                ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: home)
            }
            try? FileManager.default.removeItem(at: root)
        }
        try seed(home: homeA, project: project, active: 2, archived: 1, snapshotBytes: 17)
        try seed(home: homeB, project: project, active: 0, archived: 2, snapshotBytes: 29)
        let a = makeState(home: homeA, project: project)
        let b = makeState(home: homeB, project: project)
        let empty = makeState(home: homeEmpty, project: project)

        let aStats = a.loadStorageStats()
        let bStats = b.loadStorageStats()
        #expect(aStats.sessionCountsByProject.first?.projectId == ChatSession.normalizedPath(project.path))
        #expect(aStats.totalActiveSessions == 2)
        #expect(aStats.totalArchivedSessions == 1)
        #expect(aStats.messageCount == 3)
        #expect(aStats.snapshotSize == 17)
        #expect(bStats.totalActiveSessions == 0)
        #expect(bStats.totalArchivedSessions == 2)
        #expect(bStats.messageCount == 2)
        #expect(bStats.snapshotSize == 29)

        let explicit = a.loadStorageStats(homeDirectory: homeB)
        #expect(explicit.totalArchivedSessions == 2 && explicit.messageCount == 2 && explicit.snapshotSize == 29)
        #expect(a.loadStorageStats().snapshotSize == 17)
        #expect(a.loadStorageStats().totalActiveSessions == 2)

        let emptyStats = empty.loadStorageStats()
        #expect(emptyStats.messageCount == 0 && emptyStats.snapshotSize == 0)
        #expect(emptyStats.totalActiveSessions == 0 && emptyStats.totalArchivedSessions == 0)
        let absent = MyCoderPaths.appDir(homeDirectory: homeEmpty).appendingPathComponent("snapshots")
        #expect(!FileManager.default.fileExists(atPath: absent.path), "Reading statistics must not create a legacy snapshot directory")
    }
}
