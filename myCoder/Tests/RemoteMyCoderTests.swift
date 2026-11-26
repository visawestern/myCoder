import Foundation
import Testing
import Security
@testable import myCoder

/// Тесты защищённого remotely-канала: чистые helper'ы и DI-подмена
/// контроллера. Сеть и Keychain в юнит-тесты не попадают.
@Suite("Remote myCoder connection")
struct RemoteMyCoderTests {

    // MARK: - Token

    @Test func tokenIsStableAndComparedInConstantTime() {
        let store = InMemoryRemoteTokenStore()
        let first = RemoteMyCoderSession.token(store: store)
        #expect(first.count == 43)
        #expect(first.range(of: "[A-Za-z0-9_-]+", options: .regularExpression) != nil)
        #expect(RemoteMyCoderSession.token(store: store) == first)
        #expect(RemoteMyCoderSession.isValidToken(first, expected: first))
        #expect(!RemoteMyCoderSession.isValidToken(first + "x", expected: first))
        #expect(!RemoteMyCoderSession.isValidToken("", expected: first))
        #expect(!RemoteMyCoderSession.isValidToken("abc", expected: ""))
    }

    // MARK: - Request envelope

    @Test func handshakeRequestUsesHTTPSAndTokenHeader() throws {
        let body = try JSONSerialization.data(withJSONObject: ["token": "t", "key": "k"])
        let request = RemoteMyCoderClient.makeRequest(
            host: "192.168.1.7", port: 8767, path: "/api/remote/handshake",
            token: "t", body: body, contentType: "application/json")
        #expect(request.url?.absoluteString == "https://192.168.1.7:8767/api/remote/handshake")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: RemoteMyCoderSession.tokenHeader) == "t")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.httpBody == body)
    }

    @Test func sealedCallCarriesSessionHeader() throws {
        let request = RemoteMyCoderClient.makeRequest(
            host: "localhost", port: 9000, path: "/api/remote/call",
            token: "tok", body: Data("v1.a.b".utf8), contentType: "text/plain",
            sessionID: "session-1")
        #expect(request.url?.scheme == "https")
        #expect(request.value(forHTTPHeaderField: RemoteMyCoderSession.sessionHeader) == "session-1")
        #expect(request.httpBody == Data("v1.a.b".utf8))
    }

    @Test func pinningDigestMatchesBundledCertificate() throws {
        let url = RepoRoot.url.appendingPathComponent("myCoder/Sources/Resources/RemoteLocalIdentity.p12")
        let identity = try RemoteTLS.loadIdentity(at: url)
        var certificate: SecCertificate?
        #expect(SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess)
        var trust: SecTrust?
        #expect(SecTrustCreateWithCertificates(certificate! as CFTypeRef, nil, &trust) == errSecSuccess)
        #expect(RemoteTLS.isPinned(trust!))
        #expect((SecCertificateCopyData(certificate!) as Data).count > 100)
    }

    // MARK: - Router actions with injected controller

    @MainActor
    @Test func actionsDriveRemoteController() async throws {
        let fake = FakeRemoteController()
        let original = RemoteActionRuntime.controller
        RemoteActionRuntime.controller = fake
        defer { RemoteActionRuntime.controller = original }
        let state = AppState(defaults: UserDefaults(suiteName: "remote-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared

        let connected = try await router.perform(action: "remote.connect", params: [
            "host": "10.0.0.2", "port": 8767, "token": "secret"
        ], appState: state)
        #expect(connected["ok"] as? Bool == true)
        #expect(fake.host == "10.0.0.2")
        #expect(fake.token == "secret")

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
        #expect(RemoteActionDisplay.screenshot == Data([1, 2, 3, 4, 5, 6, 7, 8]))

        _ = try await router.perform(action: "remote.disconnect", params: [:], appState: state)
        #expect(fake.disconnected)
        #expect(RemoteActionDisplay.state == nil)
    }

    // MARK: - Server route without network

    @Test func serverRejectsMissingTokenAndAcceptsHandshake() async {
        let server = MyCoderAPIServer.shared
        let original = server.remoteTokenStore
        let store = InMemoryRemoteTokenStore("unit-token")
        server.remoteTokenStore = store
        defer { server.remoteTokenStore = original }

        let denied = await server.routeRemoteRequest(
            method: "POST", path: "/api/remote/handshake", body: "{}",
            headers: "POST /api/remote/handshake HTTP/1.1\r\nHost: x\r\n")
        #expect(denied.hasPrefix("HTTP/1.1 401"))

        let key = RemoteCipher.makeSessionKey()
        let body = try! JSONSerialization.data(withJSONObject: [
            "token": "unit-token", "key": key.base64EncodedString()
        ])
        let granted = await server.routeRemoteRequest(
            method: "POST", path: "/api/remote/handshake",
            body: String(decoding: body, as: UTF8.self),
            headers: "POST /api/remote/handshake HTTP/1.1\r\nX-MyCoder-Token: unit-token\r\n")
        #expect(granted.hasPrefix("HTTP/1.1 200"))
        #expect(granted.contains("sessionId"))
    }
}

/// Тестовый контроллер: записывает вызовы, возвращает фиксированные данные.
private final class FakeRemoteController: RemoteControlling {
    var host: String?
    var token: String?
    var actions: [String] = []
    var lastParams: [String: Any] = [:]
    var disconnected = false
    var isConnected: Bool { !disconnected }

    func connect(host: String, port: UInt16, token: String) async throws -> [String: Any] {
        self.host = host
        self.token = token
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
