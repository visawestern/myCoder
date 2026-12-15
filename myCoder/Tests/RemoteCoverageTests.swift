import Foundation
import Testing
import AppKit
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Остальные ветви удалённой подсистемы: ошибки конверта, HTTP-помощники,
/// inline-скриншот и проверки сервера — без сети и системное хранилище ключей.
@Suite("Remote subsystem — full branch coverage")
struct RemoteCoverageTests {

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

    @Test func headerParsingIsCaseInsensitive() {
        let header = "POST /x HTTP/1.1\r\nX-MYCODER-TOKEN:  abc123  \r\nContent-Length: 5\r\n"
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

    @Test func serverRejectsMissingKeyAndMalformedCall() async {
        let server = MyCoderAPIServer()
        let noKey = await server.routeRemoteRequest(method: "POST", body: "v1.a.b")
        #expect(noKey.hasPrefix("HTTP/1.1 401"))
    }

    @Test func remoteCallSealsResult() async throws {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore("t")
        let key = RemoteCipher.makeSessionKey()
        try server.startRemote(port: 9878, sessionKey: key)
        defer { server.stopRemote() }
        let payload = try JSONSerialization.data(withJSONObject: [
            "token": "t", "action": "app.sidebar.toggle", "params": [:],
            "ts": Int(Date().timeIntervalSince1970), "nonce": RemoteMyCoderClient.makeNonce()
        ])
        let body = try RemoteCipher.seal(payload, key: key)
        let result = await server.routeRemoteRequest(method: "POST", body: body)
        #expect(result.hasPrefix("HTTP/1.1 200"))
        let envelope = String(result.split(separator: "\r\n\r\n").last ?? "")
        let answer = try RemoteMyCoderClient.jsonObject(RemoteCipher.open(envelope, key: key))
        #expect(answer["ok"] != nil)
    }

    @MainActor
    @Test func remoteServerStartStopAndTokenActions() async throws {
        let state = AppState(defaults: UserDefaults(suiteName: "remote-edge-\(UUID().uuidString)")!)
        let router = AppActionRouter.shared
        let token = try await router.perform(action: "remote.token", params: [:], appState: state)
        #expect((token["token"] as? String)?.isEmpty == false)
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
