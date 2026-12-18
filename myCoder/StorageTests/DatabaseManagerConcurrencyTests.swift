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
            // Запрос может попасть между сбросом и открытием (notInitialized)
            // или на свежую связь до создания схемы: это ожидаемые ошибки
            // запроса. Тест ловит гонку за саму ссылку на связь: её видит
            // TSan, а без замка чтение шло по освобождаемой связи.
            do {
                _ = try manager.getAllProjects()
                answered.withLock { $0 += 1 }
            } catch {
                return
            }
        }

        manager.reopenAfterReset()
        try manager.insertProject(id: "after", name: "After", path: "/tmp/after")
        #expect(try manager.getAllProjects().contains { $0.id == "after" })
        #expect(answered.withLock { $0 } > 0)
    }
}
