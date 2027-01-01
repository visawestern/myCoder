import Foundation
import MyCoderStorageTestSupport
import SQLite
import Testing
import MyCoderCore
@testable import MyCoderStorage

@Suite("Context reason survives a chat reload", .timeLimit(.minutes(1)))
struct ContextSummaryPersistenceTests {
    @Test("Both history loaders restore the reason even without a context pack")
    func contextSummarySurvivesReopeningTheDatabase() throws {
        let directory = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("context-summary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            do { try FileManager.default.removeItem(at: directory) }
            catch { Issue.record("Could not delete the test fixture: \(error)") }
        }
        let path = directory.appendingPathComponent("history.sqlite").path
        let sessionID = "context-summary-chat"
        let summary = "Чат без проекта — контекста нет."
        do {
            let writer = DatabaseManager(inMemory: true)
            let connection = try Connection(path)
            try writer.createTables(on: connection)
            try connection.execute("PRAGMA foreign_keys = ON")
            writer.db = connection
            let chatOwner = ChatSession.standaloneProjectKey
            try writer.insertProject(id: chatOwner, name: "Fixture", path: directory.path)
            try writer.insertSession(id: sessionID, projectId: chatOwner, title: "Fixture", directory: chatOwner)
            let bridge = DatabaseBridge(db: writer, projectHomeDirectory: directory)
            let message = Message(
                id: "with-summary", role: .user, content: "Почему нет контекста?",
                contextSummary: summary
            )
            let control = Message(id: "without-summary", role: .assistant, content: "Соседнее сообщение")
            try #require(bridge.saveMessageReportingFailure(message, sessionId: sessionID))
            try #require(bridge.saveMessageReportingFailure(control, sessionId: sessionID))
        }

        // New SQLite connection and bridge: no use of old objects or original messages.
        let reader = DatabaseManager(inMemory: true)
        reader.db = try Connection(path, readonly: true)
        let bridge = DatabaseBridge(db: reader, projectHomeDirectory: directory)
        for loaded in [bridge.loadMessages(sessionId: sessionID), bridge.loadMessagesFull(sessionId: sessionID)] {
            try #require(loaded.count == 2)
            let message = try #require(loaded.first { $0.id == "with-summary" })
            let control = try #require(loaded.first { $0.id == "without-summary" })
            #expect(message.contextSummary == summary)
            #expect(message.parts.isEmpty)
            #expect(control.contextSummary == nil)
        }
    }
}
