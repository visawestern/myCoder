import Foundation
import SQLite
import Synchronization
import Testing
@testable import MyCoderStorage

/// Книга, п. 4.2: `DatabaseManager` — одно из трёх оставшихся исключений
/// `@unchecked Sendable`. Ссылку на SQLite-связь охраняет `connectionLock`,
/// сами запросы сериализует `Connection`. Тесты проверяют оба обещания:
/// сброс кэша не рвёт запрос, который уже взял связь, и смена связи из
/// одного потока не гоняется с запросами из других (прогонять и под
/// `swift test --sanitize=thread`).
@Suite("DatabaseManager — исключение @unchecked (book 4.2)", .serialized, .timeLimit(.minutes(1)))
struct DatabaseManagerConcurrencyTests {

    @Test("Запрос, взявший связь до сброса, дочитывает её до конца")
    func inFlightQuerySurvivesReset() throws {
        let manager = DatabaseManager(inMemory: true)
        try manager.insertProject(id: "a", name: "A", path: "/tmp/a")
        let inFlight = try #require(manager.db)

        manager.disconnectForReset()

        #expect(manager.db == nil)
        #expect(try inFlight.scalar("SELECT count(*) FROM projects") as? Int64 == 1)
        #expect(throws: DatabaseError.self) { try manager.getAllProjects() }
    }

    @Test("Повторное открытие из многих потоков сразу открывает одну связь")
    func concurrentReopenOpensOneConnection() throws {
        let manager = DatabaseManager(inMemory: true)
        manager.disconnectForReset()
        let opened = Mutex<Set<ObjectIdentifier>>([])

        DispatchQueue.concurrentPerform(iterations: 32) { _ in
            manager.reopenAfterReset()
            if let connection = manager.db {
                opened.withLock { _ = $0.insert(ObjectIdentifier(connection)) }
            }
        }

        #expect(opened.withLock { $0.count } == 1)
        try manager.insertProject(id: "b", name: "B", path: "/tmp/b")
        #expect(try manager.getAllProjects().map(\.id) == ["b"])
    }

    @Test("Первая видимая связь после открытия уже содержит схему")
    func reopenedConnectionIsPublishedAfterSchemaPreparation() throws {
        let manager = DatabaseManager(inMemory: true)
        for _ in 0..<40 {
            manager.disconnectForReset()
            let finished = DispatchGroup()
            DispatchQueue.global(qos: .userInitiated).async(group: finished) {
                manager.reopenAfterReset()
            }

            let deadline = ContinuousClock.now + .seconds(5)
            var visible: Connection?
            while ContinuousClock.now < deadline {
                visible = manager.db
                if visible != nil { break }
                Thread.sleep(forTimeInterval: 0.000025)
            }
            let connection = try #require(visible)
            // Check the actual snapshot already returned to a concurrent
            // reader, not a later lookup that might hide the race.
            #expect(throws: Never.self) {
                _ = try connection.prepare("SELECT default_provider_id FROM projects LIMIT 0")
                _ = try connection.prepare("SELECT provider_id FROM sessions LIMIT 0")
                _ = try connection.prepare("SELECT content FROM messages_fts LIMIT 0")
            }
            try #require(finished.wait(timeout: .now() + 5) == .success)
        }
    }

    @Test("400 запросов из разных потоков, пока связь сбрасывают и открывают заново")
    func queriesWhileConnectionIsSwapped() throws {
        let manager = DatabaseManager(inMemory: true)
        let answered = Mutex(0)

        DispatchQueue.concurrentPerform(iterations: 400) { index in
            if index.isMultiple(of: 40) {
                manager.disconnectForReset()
                manager.reopenAfterReset()
                return
            }
            // В промежутке между сбросом и открытием допустим notInitialized.
            // Опубликованное соединение уже имеет схему; другие ошибки
            // показали бы преждевременную публикацию или гонку за ссылку.
            do {
                _ = try manager.getAllProjects()
                answered.withLock { $0 += 1 }
            } catch DatabaseError.notInitialized {
                return
            } catch {
                Issue.record("Запрос увидел неподготовленное соединение: \(error)")
            }
        }

        manager.reopenAfterReset()
        try manager.insertProject(id: "after", name: "After", path: "/tmp/after")
        #expect(try manager.getAllProjects().contains { $0.id == "after" })
        #expect(answered.withLock { $0 } > 0)
    }
}
