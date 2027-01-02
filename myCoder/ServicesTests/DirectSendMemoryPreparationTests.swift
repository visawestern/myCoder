import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderStorage
import MyCoderStorageTestSupport

@MainActor
@Suite("Direct-send memory preparation")
struct DirectSendMemoryPreparationTests {
    private let chat = "same-chat"
    private let row = "same-message"

    private func fixture(project: URL, home: URL, instruction: String) throws -> DatabaseBridge {
        let bridge = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        bridge.createSession(id: chat, projectId: project.path, title: "Synthetic", directory: project.path)
        try #require(bridge.sessionExistence(id: chat) == true)
        let persisted = Message(id: row, role: .user, content: instruction, isFinished: true)
        try #require(bridge.saveMessageReportingFailure(persisted, sessionId: chat))
        return bridge
    }

    @Test("The owning saved tail and unpersisted feed are mined once; journal counts only new facts")
    func recordsPersistedAndUnsavedMemoryOnceInOwningDatabase() async throws {
        let root = try TestDatabaseScratch.directory("direct-turn-memory")
        let directory = root.appendingPathComponent("Project", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let project = URL(fileURLWithPath: ChatSession.normalizedPath(directory.path), isDirectory: true)
        let homeA = root.appendingPathComponent("OwnerA", isDirectory: true)
        let homeB = root.appendingPathComponent("OwnerB", isDirectory: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: homeA)
            ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: homeB)
            try? FileManager.default.removeItem(at: root)
        }
        let ownerA = try fixture(project: project, home: homeA, instruction: "Always keep the display ordering stable.")
        let ownerB = try fixture(project: project, home: homeB, instruction: "Never forget the archived chart.")
        #expect(ownerA.sessionDirectory(forSessionID: chat) == project.path)
        #expect(ownerB.sessionDirectory(forSessionID: chat) == project.path)
        let feedA = [
            Message(id: row, role: .user, content: "Always prefer this stale duplicate instead."),
            Message(id: "new", role: .user, content: "Remember: display headings use title case."),
        ]
        let expectedA = Set(["Always keep the display ordering stable.", "display headings use title case."])
        let expectedB = ["Never forget the archived chart."]

        let first = await DirectSendMemoryPreparation.collect(
            projectPath: project.path, sessionID: chat, database: ownerA, visibleMessages: { feedA })
        #expect(first.warning == nil)
        #expect(first.journalStatus == .done)
        #expect(first.journalResult == "Чанков памяти: 2 (новых из переписки: 2).")
        #expect(Set(first.chunks.map(\.text)) == expectedA)
        #expect(Set(first.chunks.compactMap(\.sourceMessageID)) == [row, "new"])

        let secondOwner = await DirectSendMemoryPreparation.collect(
            projectPath: project.path, sessionID: chat, database: ownerB, visibleMessages: { [] })
        #expect(secondOwner.chunks.map(\.text) == expectedB)
        #expect(secondOwner.journalResult == "Чанков памяти: 1 (новых из переписки: 1).")

        ProjectDatabaseManager.evictProject(projectPath: project.path, homeDirectory: homeA)
        let reopened = await DirectSendMemoryPreparation.collect(
            projectPath: project.path, sessionID: chat, database: ownerA, visibleMessages: { feedA })
        #expect(reopened.warning == nil)
        #expect(reopened.journalStatus == .done)
        #expect(reopened.journalResult == "Чанков памяти: 2.")
        #expect(Set(reopened.chunks.map(\.text)) == expectedA)
        let persisted = try TestDatabaseScratch.manager(forProjectPath: project.path, home: homeA).makeMemoryStore()
        #expect(try persisted.count() == 2)
    }

    @Test("Failure to load memory reports a failed read and does not read the feed")
    func failureIsNotAnEmptySuccessfulRead() async throws {
        let home = try TestDatabaseScratch.directory("unavailable-direct-turn-memory")
        defer { try? FileManager.default.removeItem(at: home) }
        let missingProject = home.appendingPathComponent("MissingProject")
        let owner = DatabaseBridge(db: .createInMemory(), projectHomeDirectory: home)
        var readFeed = false

        let failed = await DirectSendMemoryPreparation.collect(
            projectPath: missingProject.path, sessionID: chat, database: owner,
            visibleMessages: {
                readFeed = true
                return []
            })
        #expect(!readFeed)
        #expect(failed.chunks.isEmpty)
        #expect(failed.warning?.isEmpty == false)
        #expect(failed.journalStatus == .warning)
        #expect(failed.journalResult.hasPrefix("Память проекта не прочитана:"))
    }
}
