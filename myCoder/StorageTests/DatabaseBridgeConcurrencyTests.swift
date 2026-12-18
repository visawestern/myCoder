import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage

/// Книга, п. 4.2: `DatabaseBridge` — одно из трёх оставшихся исключений
/// `@unchecked Sendable` (мост над `DatabaseManager`, чья SQLite-связь не
/// `Sendable` и сериализуется его собственной очередью). Тест пишет и читает
/// историю одного чата из многих потоков сразу.
@Suite("DatabaseBridge — исключение @unchecked (book 4.2)", .serialized, .timeLimit(.minutes(1)))
struct DatabaseBridgeConcurrencyTests {

    @Test("200 записей и чтений из разных потоков: ни одна запись не потеряна")
    func concurrentSavesAndReads() throws {
        let projectPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("dbbridge-concurrency-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: projectPath, withIntermediateDirectories: true)
        defer {
            ProjectDatabaseManager.evictProject(projectPath: projectPath)
            try? FileManager.default.removeItem(atPath: projectPath)
        }
        let bridge = DatabaseBridge.shared
        let sessionID = "concurrency-\(UUID().uuidString)"
        bridge.createSession(id: sessionID, projectId: projectPath, title: "Chat", directory: projectPath)

        let maxSeen = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 200) { index in
            bridge.saveMessage(Message(id: "m-\(index)", role: index.isMultiple(of: 2) ? .user : .assistant,
                                       content: "text \(index)", isFinished: true),
                               sessionId: sessionID)
            let seen = bridge.loadMessages(sessionId: sessionID).count
            maxSeen.withLock { $0 = max($0, seen) }
        }

        let stored = bridge.loadMessages(sessionId: sessionID)
        #expect(stored.count == 200)
        #expect(Set(stored.map(\.id)) == Set((0..<200).map { "m-\($0)" }))
        #expect(maxSeen.withLock { $0 } <= 200)
    }
}
