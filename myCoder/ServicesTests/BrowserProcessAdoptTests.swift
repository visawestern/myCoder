import Foundation
import Testing

import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Порт занят живым AntiBrowser (owner 2026-12-15): приложение
/// подключается к нему по API и никогда его не закрывает.
@MainActor
@Suite("BrowserProcess — подключение к живому движку")
struct BrowserProcessAdoptTests {

    @Test("живой AntiBrowser на порту: adopt, а не portOccupied")
    func adoptLiveEngine() async throws {
        let port = BrowserProcessAdoptLogic.freePort()
        let server = try FakeVersionServer(port: port, body: #"{"name":"AntiBrowser","version":"156"}"#)
        defer { server.stop() }

        let result = await BrowserProcessAdoptLogic.decide(
            port: port,
            lockPID: nil,
            ownedAlive: false,
            versionBody: await server.body()
        )
        #expect(result == .adopt)
    }

    @Test("ответ не AntiBrowser: порт занят чужим — отказ как раньше")
    func foreignServerRefused() async throws {
        let port = BrowserProcessAdoptLogic.freePort()
        let server = try FakeVersionServer(port: port, body: #"{"hello":"world"}"#)
        defer { server.stop() }

        let result = await BrowserProcessAdoptLogic.decide(
            port: port,
            lockPID: nil,
            ownedAlive: false,
            versionBody: await server.body()
        )
        #expect(result == .refusePortOccupied)
    }

    @Test("свой живой процесс по lock-файлу: adopt без сети")
    func ownedAliveAdopts() async {
        let result = await BrowserProcessAdoptLogic.decide(
            port: 5390,
            lockPID: 424242,
            ownedAlive: true,
            versionBody: nil
        )
        #expect(result == .adopt)
    }

    @Test("adopt записывает живой PID слушателя в lock-файл профиля")
    func adoptWritesLock() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-adopt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockURL = dir.appendingPathComponent("mycoder.lock")
        BrowserProcessAdoptLogic.writeLock(pid: 37401, to: lockURL)
        let text = try String(contentsOf: lockURL, encoding: .utf8)
        #expect(text.trimmingCharacters(in: .whitespacesAndNewlines) == "37401")
    }

    @Test("тело /version живого движка распознаётся по name=AntiBrowser")
    func recognizesEngineBody() {
        #expect(BrowserProcessAdoptLogic.isAntiBrowserVersionBody(
            #"{"api":1,"name":"AntiBrowser","version":"156.0.8078.48"}"#))
        #expect(!BrowserProcessAdoptLogic.isAntiBrowserVersionBody(#"{"name":"Other"}"#))
        #expect(!BrowserProcessAdoptLogic.isAntiBrowserVersionBody(nil))
    }
}

/// Минимальный HTTP-сервер `/version` на свободном порту (только тесты).
private final class FakeVersionServer: @unchecked Sendable {
    let port: Int
    private let body: String
    private var listener: Int32 = -1

    init(port: Int, body: String) throws {
        self.port = port
        self.body = body
        listener = Darwin.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP)
        guard listener >= 0 else { throw NSError(domain: "adopt-test", code: 1) }
        var reuse: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port)).bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(listener, 16) == 0 else {
            Darwin.close(listener)
            throw NSError(domain: "adopt-test", code: 2)
        }
        Thread.detachNewThread { [weak self] in self?.serveLoop() }
    }

    private func serveLoop() {
        while true {
            var clientAddr = sockaddr()
            var len = socklen_t(MemoryLayout<sockaddr>.size)
            let fd = Darwin.accept(listener, &clientAddr, &len)
            if fd < 0 { return }
            var buf = [UInt8](repeating: 0, count: 2048)
            _ = Darwin.recv(fd, &buf, buf.count, 0)
            let payload = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            _ = payload.withCString { Darwin.send(fd, $0, strlen($0), 0) }
            Darwin.close(fd)
        }
    }

    func body() async -> String? {
        guard let url = URL(string: "http://127.0.0.1:\(port)/version") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func stop() {
        if listener >= 0 { Darwin.close(listener); listener = -1 }
    }
}
