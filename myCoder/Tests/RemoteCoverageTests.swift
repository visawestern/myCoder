import Foundation
import Testing
import AppKit
@testable import myCoder

/// Дополнительные чистые ветви новой удалённой подсистемы: ошибки,
/// помощники HTTP и inline-скриншот (без сети и без реального окна).
@Suite("Remote subsystem — full branch coverage")
struct RemoteCoverageTests {

    // MARK: - RemoteCipher error branches

    @Test func cipherRejectsMalformedEnvelope() {
        for bad in ["", "v1", "v1.abc", "v2.YWJj.YWJj", "v1.!!!.YWJj"] {
            #expect(throws: (any Error).self) {
                try RemoteCipher.open(bad, key: RemoteCipher.makeSessionKey())
            }
        }
    }

    @Test func cipherRejectsShortKeyOnOpen() {
        #expect(throws: RemoteCipher.CipherError.invalidKey) {
            try RemoteCipher.open("v1.YWJj.YWJj", key: Data([1]))
        }
    }

    // MARK: - TLS failures

    @Test func badIdentityFileIsRejected() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("bad-identity-\(UUID().uuidString).p12")
        try Data("not a pkcs12".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: RemoteTLSError.identityInvalid) {
            _ = try RemoteTLS.loadIdentity(at: url)
        }
    }

    @Test func missingIdentityFileIsRejected() {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("missing-\(UUID().uuidString).p12")
        #expect(throws: (any Error).self) { _ = try RemoteTLS.loadIdentity(at: url) }
    }

    // MARK: - Server helpers

    @Test func headerParsingIsCaseInsensitive() {
        let header = "POST /x HTTP/1.1\r\nHost: x\r\nX-MYCODER-TOKEN:  abc123  \r\nContent-Length: 5\r\n"
        #expect(MyCoderAPIServer.header("X-MyCoder-Token", in: header) == "abc123")
        #expect(MyCoderAPIServer.header("missing", in: header).isEmpty)
    }

    @Test func errorResponsesHaveCorrectStatus() {
        let server = MyCoderAPIServer()
        for status in [400, 401, 404, 500] {
            let text = server.remoteError(status, "boom")
            #expect(text.hasPrefix("HTTP/1.1 \(status)"))
            #expect(text.contains("\"error\":\"boom\""))
        }
        let plain = MyCoderAPIServer.textResponse("v1.a.b")
        #expect(plain.hasPrefix("HTTP/1.1 200"))
        #expect(plain.hasSuffix("v1.a.b"))
    }

    @Test func jsonObjectRejectsNonObject() throws {
        #expect(throws: (any Error).self) {
            _ = try MyCoderAPIServer.jsonObject(Data("[1,2]".utf8))
        }
        #expect(throws: (any Error).self) {
            _ = try RemoteMyCoderClient.jsonObject(Data("null".utf8))
        }
        let good = try MyCoderAPIServer.jsonObject(Data(#"{"a":1}"#.utf8))
        #expect(good["a"] as? Int == 1)
    }

    @Test func errorTextFallsBack() {
        #expect(RemoteMyCoderClient.errorText([:]) == "unknown error")
        #expect(RemoteMyCoderClient.errorText(["error": "bad"]) == "bad")
    }

    @Test func remoteRouteRejectsUnknownSessionAndMalformedCall() async {
        let server = MyCoderAPIServer()
        let store = InMemoryRemoteTokenStore("t")
        let original = server.remoteTokenStore
        server.remoteTokenStore = store
        defer { server.remoteTokenStore = original }

        let noSession = await server.routeRemoteRequest(
            method: "POST", path: "/api/remote/call", body: "v1.a.b",
            headers: "X-MyCoder-Token: t\r\nX-MyCoder-Session: nope\r\n")
        #expect(noSession.hasPrefix("HTTP/1.1 401"))

        let key = RemoteCipher.makeSessionKey()
        server.remoteSessionKeys["live"] = key
        defer { server.remoteSessionKeys.removeValue(forKey: "live") }
        let badEnvelope = await server.routeRemoteRequest(
            method: "POST", path: "/api/remote/call", body: "broken",
            headers: "X-MyCoder-Token: t\r\nX-MyCoder-Session: live\r\n")
        #expect(badEnvelope.hasPrefix("HTTP/1.1 400"))

        let unknown = await server.routeRemoteRequest(
            method: "GET", path: "/api/remote/unknown", body: "",
            headers: "X-MyCoder-Token: t\r\n")
        #expect(unknown.hasPrefix("HTTP/1.1 404"))
    }

    @Test func remoteCallSealsResult() async throws {
        let server = MyCoderAPIServer()
        let store = InMemoryRemoteTokenStore("t")
        let originalStore = server.remoteTokenStore
        server.remoteTokenStore = store
        defer { server.remoteTokenStore = originalStore }
        let key = RemoteCipher.makeSessionKey()
        server.remoteSessionKeys["seal"] = key
        defer { server.remoteSessionKeys.removeValue(forKey: "seal") }

        let payload = try JSONSerialization.data(withJSONObject: [
            "action": "app.sidebar.toggle", "params": [:]
        ])
        let body = try RemoteCipher.seal(payload, key: key)
        let result = await server.routeRemoteRequest(
            method: "POST", path: "/api/remote/call", body: body,
            headers: "X-MyCoder-Token: t\r\nX-MyCoder-Session: seal\r\n")
        #expect(result.hasPrefix("HTTP/1.1 200"))
        let envelope = String(result.split(separator: "\r\n\r\n").last ?? "")
        let plain = try RemoteCipher.open(envelope, key: key)
        let answer = try RemoteMyCoderClient.jsonObject(plain)
        #expect(answer["ok"] != nil)
    }

    // MARK: - Router remaining branches

    @MainActor
    @Test func remoteServerStartStopAndTokenActions() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "remote-edge-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        let token = try await router.perform(action: "remote.token", params: [:], appState: state)
        #expect((token["token"] as? String)?.isEmpty == false)

        // Остановка без запущенного листнера — безопасный no-op.
        let stopped = try await router.perform(action: "remote.server.stop", params: [:], appState: state)
        #expect(stopped["ok"] as? Bool == true)
    }

    @MainActor
    @Test func inlineScreenshotUsesInjectedCapture() async throws {
        let original = AppWindowCapture.captureProvider
        let shot = AppWindowCapture.Shot(
            pngData: Data([137, 80, 78, 71]), width: 20, height: 10,
            method: "test", windowTitle: "window", pointSize: CGSize(width: 20, height: 10))
        AppWindowCapture.captureProvider = { shot }
        defer { AppWindowCapture.captureProvider = original }
        let result = try AppActionRouter.shared.screenshot(params: ["inline": true])
        #expect(result["base64"] as? String == shot.pngData.base64EncodedString())
        #expect(result["width"] as? Int == 20)

        AppWindowCapture.captureProvider = { nil }
        #expect(throws: (any Error).self) {
            _ = try AppActionRouter.shared.screenshot(params: ["inline": true])
        }
    }
}
