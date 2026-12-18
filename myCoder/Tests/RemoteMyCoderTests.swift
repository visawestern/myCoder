import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage
import MyCoderTestSupport

/// Тесты защищённого удалённого канала без системного хранилища ключей и без TLS:
/// ключ и токен переданы вне сети, по проводу идёт только GCM-конверт.
@Suite("Remote myCoder connection")
struct RemoteMyCoderTests {

    @Test func tokenIsStableAndComparedInConstantTime() {
        let store = InMemoryRemoteTokenStore()
        let first = RemoteMyCoderSession.token(store: store)
        #expect(first.count == 43)
        #expect(RemoteMyCoderSession.token(store: store) == first)
        #expect(RemoteMyCoderSession.isValidToken(first, expected: first))
        #expect(!RemoteMyCoderSession.isValidToken(first + "x", expected: first))
        #expect(!RemoteMyCoderSession.isValidToken("", expected: first))
        #expect(!RemoteMyCoderSession.isValidToken("abc", expected: ""))
    }

    @Test func connectAcceptsOnly16ByteKey() async throws {
        // `connect` только запоминает адрес и ключ, сети не трогает. Порт не
        // передаём: проверяем штатное значение, а не повторяем его литерал
        // (книга, п. 6.6 — номеров портов в тестах нет).
        let client = RemoteMyCoderClient()
        await #expect(throws: (any Error).self) {
            try await client.connect(host: "127.0.0.1", token: "t", sessionKey: "YWJj")
        }
        let key = RemoteCipher.makeSessionKey().base64EncodedString()
        let result = try await client.connect(host: "10.0.0.2", token: "t", sessionKey: key)
        #expect(result["ok"] as? Bool == true)
        #expect(client.connection?.host == "10.0.0.2")
        #expect(client.connection?.port == RemoteMyCoderSession.tlsPort)
        #expect(client.connection?.key.count == 16)
    }

    @Test func sealedCallUsesHTTPAndCarriesTokenInside() throws {
        let port = RemoteMyCoderSession.tlsPort
        let request = try RemoteMyCoderClient.makeRequest(
            host: "192.168.1.7", port: port, path: "/api/remote/call",
            body: Data("v1.a.b".utf8))
        #expect(request.url?.absoluteString == "http://192.168.1.7:\(port)/api/remote/call")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "X-MyCoder-Token") == nil)
        #expect(request.httpBody == Data("v1.a.b".utf8))
    }

    @Test func malformedHostThrowsInsteadOfCrashing() {
        // F-R6-7: опечатка в поле хоста раньше роняла приложение force-unwrap'ом.
        #expect(throws: (any Error).self) {
            try RemoteMyCoderClient.makeRequest(
                host: "bad host", port: RemoteMyCoderSession.tlsPort, path: "/x", body: Data())
        }
        #expect(throws: (any Error).self) {
            try RemoteMyCoderClient.makeRequest(
                host: "[::1", port: RemoteMyCoderSession.tlsPort, path: "/x", body: Data())
        }
    }

    @MainActor
    @Test func actionsDriveRemoteController() async throws {
        let fake = FakeRemoteController()
        let original = RemoteActionRuntime.controller
        RemoteActionRuntime.controller = fake
        defer { RemoteActionRuntime.controller = original }
        let state = AppState(defaults: TestDefaults("remote"))
        let router = AppActionRouter.shared
        let key = RemoteCipher.makeSessionKey().base64EncodedString()

        // Без "port" в параметрах роутер берёт штатный порт удалённого доступа.
        let connected = try await router.perform(action: "remote.connect", params: [
            "host": "10.0.0.2", "token": "secret", "sessionKey": key
        ], appState: state)
        #expect(connected["ok"] as? Bool == true)
        #expect(fake.host == "10.0.0.2")
        #expect(fake.port == RemoteMyCoderSession.tlsPort)
        #expect(fake.sessionKey == key)

        let invoked = try await router.perform(action: "remote.invoke", params: [
            "action": "ui.invoke", "params": ["action": "app.sidebar.toggle"]
        ], appState: state)
        #expect(invoked["ok"] as? Bool == true)
        #expect(fake.actions == ["ui.invoke"])
        #expect(fake.lastParams["action"] as? String == "app.sidebar.toggle")

        let snapshot = try await router.perform(action: "remote.state", params: [:], appState: state)
        #expect(snapshot["app"] as? String == "remote")

        let shot = try await router.perform(action: "remote.screenshot", params: [:], appState: state)
        #expect(shot["bytes"] as? Int == 8)

        _ = try await router.perform(action: "remote.disconnect", params: [:], appState: state)
        #expect(fake.disconnected)
    }

    @Test func serverRejectsBadTokenAndSealsResult() async throws {
        let server = MyCoderAPIServer()
        let store = InMemoryRemoteTokenStore("unit-token")
        server.remoteTokenStore = store
        let key = RemoteCipher.makeSessionKey()
        try server.startRemote(port: 0, sessionKey: key)
        defer { server.stopRemote() }

        let wrong = try Self.seal(["token": "wrong", "action": "app.state", "params": [:]], key: key)
        let denied = await server.routeRemoteRequest(method: "POST", body: wrong)
        #expect(denied.hasPrefix("HTTP/1.1 401"))

        let good = try Self.seal(["token": "unit-token", "action": "app.state", "params": [:],
                                  "ts": Int(Date().timeIntervalSince1970),
                                  "nonce": RemoteMyCoderClient.makeNonce()], key: key)
        let granted = await server.routeRemoteRequest(method: "POST", body: good)
        #expect(granted.hasPrefix("HTTP/1.1 200"))
        let envelope = String(granted.split(separator: "\r\n\r\n").last ?? "")
        let answer = try RemoteMyCoderClient.jsonObject(
            RemoteCipher.open(envelope, key: key))
        #expect(answer["ok"] != nil)
    }

    private static func seal(_ object: [String: Any], key: Data) throws -> String {
        try RemoteCipher.seal(JSONSerialization.data(withJSONObject: object), key: key)
    }
}

private final class FakeRemoteController: RemoteControlling {
    var host: String?
    var port: UInt16?
    var sessionKey: String?
    var actions: [String] = []
    var lastParams: [String: Any] = [:]
    var disconnected = false
    var isConnected: Bool { !disconnected }

    func connect(host: String, port: UInt16, token: String, sessionKey: String) async throws -> [String: Any] {
        self.host = host
        self.port = port
        self.sessionKey = sessionKey
        return ["ok": true, "sessionId": "fake-session"]
    }

    func call(action: String, params: [String: Any]) async throws -> [String: Any] {
        actions.append(action)
        lastParams = params
        return ["ok": true, "action": action]
    }

    func state() async throws -> [String: Any] { ["app": "remote"] }
    func screenshot() async throws -> Data { Data([1, 2, 3, 4, 5, 6, 7, 8]) }
    func disconnect() { disconnected = true }
}
