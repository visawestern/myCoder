import Foundation
import Network
import Testing
@testable import MyCoderUI

/// Книга, п. 4.2: удалённый канал переведён с `@unchecked Sendable` + `NSLock`
/// на `Mutex`. Тесты гоняют каждую секцию из многих задач сразу и проверяют,
/// что read-modify-write остаётся атомарным.
@Suite("Remote channel — Mutex concurrency (book 4.2)")
struct RemoteConcurrencyTests {

    @Test("RemoteReplayGuard: один nonce из 1000 задач принимается ровно один раз")
    func replayGuardAcceptsNonceOnce() async {
        let guardian = RemoteReplayGuard()
        let now = Date(timeIntervalSince1970: 1_000)
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<1_000 { group.addTask { guardian.register("same", now: now) } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(accepted == 1)
    }

    @Test("RemoteReplayGuard: 1000 разных nonce при ёмкости 500 — принято ровно 500")
    func replayGuardCapacityIsExact() async {
        let guardian = RemoteReplayGuard(capacity: 500)
        let now = Date(timeIntervalSince1970: 1_000)
        let accepted = await withTaskGroup(of: Bool.self) { group in
            for index in 0..<1_000 { group.addTask { guardian.register("n\(index)", now: now) } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(accepted == 500)
    }

    @Test("RemoteRequestReader: finishReading из 1000 задач даёт true ровно один раз")
    func readerFinishesOnce() async {
        let reader = Self.makeReader()
        let winners = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<1_000 { group.addTask { reader.finishReading() } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(winners == 1)
        #expect(reader.isFinished)
    }

    @Test("RemoteRequestReader: параллельные append не теряют байты, пустые порции игнорируются")
    func readerAppendIsAtomic() async {
        let reader = Self.makeReader()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<1_000 {
                group.addTask {
                    _ = reader.append(Data([0x41]))
                    _ = reader.append(nil)
                    _ = reader.append(Data())
                }
            }
        }
        #expect(reader.buffer.count == 1_000)
        #expect(reader.append(nil).count == 1_000)
    }

    @Test("RemoteServerRuntime: швы читаются и пишутся из многих задач без гонок")
    func runtimeSeamsAreThreadSafe() async {
        let runtime = RemoteServerRuntime()
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<1_000 {
                group.addTask {
                    runtime.readTimeout = TimeInterval(index % 7 + 1)
                    _ = runtime.readTimeout
                    _ = runtime.isListening
                    _ = runtime.activeKeyIfListening()
                }
            }
        }
        #expect((1...7).contains(runtime.readTimeout))
        #expect(runtime.activeKeyIfListening() == nil)
        #expect(runtime.reset() == nil)
    }

    @Test("RemoteMyCoderClient: disconnect из многих задач не падает и сбрасывает соединение")
    func clientDisconnectIsThreadSafe() async {
        let client = RemoteMyCoderClient()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<200 { group.addTask { client.disconnect() } }
        }
        await #expect(throws: (any Error).self) { try await client.state() }
    }

    /// Ридер на несоединённом `NWConnection`: сетевой ввод не нужен.
    ///
    /// Соединение не запускается, поэтому порт ему не нужен — `.any` вместо
    /// номера (книга, п. 6.6: номеров портов в тестах нет).
    static func makeReader() -> RemoteRequestReader {
        RemoteRequestReader(connection: NWConnection(host: "127.0.0.1", port: .any, using: .tcp))
    }
}
