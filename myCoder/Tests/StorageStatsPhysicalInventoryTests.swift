import Foundation
import Testing
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import MyCoderStorageTestSupport
@testable import MyCoderUI

/// Exercise the production storage-card projection with real file attributes
/// and logical counts, without AppState, process settings or storage actions.
@Suite("Physical inventory in storage-card presentation")
struct StorageStatsPhysicalInventoryTests {
    @Test("A second namespace changes the logical counts, not the displayed physical bytes")
    func sharedFileDoesNotMultiplyDisplayedSize() throws {
        let home = try TestDatabaseScratch.directory("storage-card-inventory")
        defer { TestDatabaseScratch.cleanup(home) }
        let shared = home.appendingPathComponent("shared.sqlite")
        let first = try ProjectDatabaseManager.openConnection(
            atFileURL: shared, projectPath: home.appendingPathComponent("one").path,
            tablePrefix: "p_0000000000000001"
        )
        let second = try ProjectDatabaseManager.openConnection(
            atFileURL: shared, projectPath: home.appendingPathComponent("two").path,
            tablePrefix: "p_0000000000000002"
        )
        try first.insertSession(id: "a", title: "First", directory: first.projectPath)
        try first.insertMessage(id: "a1", sessionId: "a", role: "user", content: "First fixture")
        try second.insertSession(id: "b", title: "Second", directory: second.projectPath)
        try second.insertMessage(id: "b1", sessionId: "b", role: "user", content: "Second fixture")
        try second.insertMessage(id: "b2", sessionId: "b", role: "assistant", content: "Second reply")
        try second.archiveSession(id: "b")

        // Both namespaces are populated before measuring the same physical
        // file; opening a new namespace may legitimately increase its size.
        let a = try snapshot(first)
        let b = try snapshot(second)
        let main = try bytes(shared)
        let wal = try bytes(URL(fileURLWithPath: shared.path + "-wal"))
        let shm = try bytes(URL(fileURLWithPath: shared.path + "-shm"))
        try #require(main > 0 && wal > 0 && shm > 0)
        let expected = main + wal + shm
        let global = ProjectStorageStatsLogic.Snapshot(
            databaseSize: 0, messageCount: 0, active: 0, archived: 0,
            projectID: ProjectStorageStatsLogic.globalIdentifier
        )
        let snapshotBytes: UInt64 = 17
        let one = StorageStats.inventory(
            databaseURLs: [first.databaseFileURL], global: global, projects: [a],
            snapshotSize: snapshotBytes
        )
        let two = StorageStats.inventory(
            databaseURLs: [first.databaseFileURL, second.databaseFileURL],
            global: global, projects: [a, b], snapshotSize: snapshotBytes
        )
        #expect(one.databaseSize == expected)
        #expect(two.databaseSize == expected)
        #expect(one.snapshotSize == snapshotBytes && two.snapshotSize == snapshotBytes)
        #expect(one.messageCount == 1 && two.messageCount == 3)
        #expect(one.sessionCountsByProject.map(\.projectId) == [a.projectID])
        #expect(two.sessionCountsByProject.map(\.projectId) == [a.projectID, b.projectID])
        #expect(one.totalActiveSessions == 1 && one.totalArchivedSessions == 0)
        #expect(two.totalActiveSessions == 1 && two.totalArchivedSessions == 1)

        let firstCard = card(one)
        let secondCard = card(two)
        let expectedSizes = [expected, snapshotBytes, expected + snapshotBytes].map {
            ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
        }
        #expect(firstCard.sizeStats.map(\.value) == expectedSizes)
        #expect(secondCard.sizeStats.map(\.value) == expectedSizes)
        #expect(firstCard.countStats.map(\.value) == ["1", "1", "0"])
        #expect(secondCard.countStats.map(\.value) == ["3", "1", "1"])
    }

    private func snapshot(_ db: ProjectDatabaseManager) throws -> ProjectStorageStatsLogic.Snapshot {
        let sessions = try db.getAllSessions(includeArchived: true)
        return .init(databaseSize: 0, messageCount: try db.messageCount(),
                     active: sessions.filter { !$0.isArchived }.count,
                     archived: sessions.filter(\.isArchived).count, projectID: db.projectPath)
    }

    private func bytes(_ url: URL) throws -> UInt64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(attrs[.size] as? NSNumber).uint64Value
    }

    private func card(_ stats: StorageStats) -> StorageMaintenancePresentation {
        StorageMaintenancePresentation(stats: stats, bulkDeletionSummary: nil,
                                       resetObservation: .init(), language: .russian)
    }
}
