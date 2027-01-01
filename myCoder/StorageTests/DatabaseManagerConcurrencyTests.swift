import Foundation
import MyCoderStorageTestSupport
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
        let disconnected = DispatchSemaphore(value: 0)
        let releaseReopen = DispatchSemaphore(value: 0)
        let writerFinished = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: writerFinished) {
            manager.disconnectForReset()
            disconnected.signal()
            guard releaseReopen.wait(timeout: .now() + 5) == .success else { return }
            manager.reopenAfterReset()
        }
        defer { releaseReopen.signal() }
        try #require(disconnected.wait(timeout: .now() + 5) == .success)
        // Read from a thread other than the writer on both sides of the
        // reopening barrier; scheduling may put every uncoordinated read in a gap.
        do {
            _ = try manager.getAllProjects()
            Issue.record("Query unexpectedly succeeded while the writer held the connection closed")
        } catch DatabaseError.notInitialized {
        } catch {
            Issue.record("Unavailable connection returned the wrong error: \(error)")
        }
        releaseReopen.signal()
        try #require(writerFinished.wait(timeout: .now() + 5) == .success)
        #expect(try manager.getAllProjects().isEmpty)

        let answered = Mutex(0)
        let unavailable = Mutex(0)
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
                unavailable.withLock { $0 += 1 }
            } catch {
                Issue.record("Запрос увидел неподготовленное соединение: \(error)")
            }
        }

        manager.reopenAfterReset()
        try manager.insertProject(id: "after", name: "After", path: "/tmp/after")
        #expect(try manager.getAllProjects().contains { $0.id == "after" })
        #expect(answered.withLock { $0 } + unavailable.withLock { $0 } == 390)
    }

    @Test("Two concurrent project pin toggles do not lose either write")
    func concurrentProjectPinTogglesPreserveParity() throws {
        let scratch = TestDatabaseScratch.runnerRoot
            .appendingPathComponent("database-pin-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let url = scratch.appendingPathComponent("registry.sqlite")
        let first = DatabaseManager(preparingAt: url)
        let second = DatabaseManager(preparingAt: url)
        try first.insertProject(id: "target", name: "Target", path: "/fixture/target")
        try first.insertProject(id: "neighbor", name: "Neighbor", path: "/fixture/neighbor")
        try first.toggleProjectPin(id: "neighbor")

        let waiting = DispatchSemaphore(value: 0)
        let retryDeadline = DispatchTime.now() + 8
        for manager in [first, second] {
            let connection = try #require(manager.db)
            connection.busyHandler { attempt in
                if attempt == 0 { waiting.signal() }
                Thread.sleep(forTimeInterval: 0.005)
                return DispatchTime.now() < retryDeadline
            }
        }

        let blocker = try Connection(url.path)
        try blocker.execute("BEGIN IMMEDIATE")
        let finished = DispatchGroup()
        let failures = Mutex<[String]>([])
        for manager in [first, second] {
            // This test blocks waiting for two SQLite writers. A busy shared
            // dispatch queue must not delay their start past the lock release.
            finished.enter()
            Thread.detachNewThread {
                defer { finished.leave() }
                do {
                    try manager.toggleProjectPin(id: "target")
                } catch {
                    failures.withLock { $0.append(error.localizedDescription) }
                }
            }
        }
        // Both writers must reach SQLite's busy boundary before either can
        // commit. A separate SELECT + UPDATE has already captured the old flag.
        let arrivalDeadline = DispatchTime.now() + 4
        let firstArrival = waiting.wait(timeout: arrivalDeadline)
        let secondArrival = waiting.wait(timeout: arrivalDeadline)
        try blocker.execute("COMMIT")
        try #require(finished.wait(timeout: retryDeadline + 2) == .success)
        try #require(firstArrival == .success && secondArrival == .success)
        try #require(failures.withLock { $0 }.isEmpty)

        let projects = try first.getAllProjects()
        #expect(projects.first { $0.id == "target" }?.isPinned == false)
        #expect(projects.first { $0.id == "neighbor" }?.isPinned == true)
        try first.toggleProjectPin(id: "missing")
        #expect(try first.getAllProjects().count == 2)
    }

}
