import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие MimoEndpoint (path/method/queryItems), MimoServeClient.url(for:),
/// MimoServeError.errorDescription и VcsDiffMode.
@MainActor
@Suite("MimoServe — эндпоинты и URL")
struct MimoServeEndpointTests {

    private func client(host: String = "127.0.0.1", port: Int = 4567) -> MimoServeClient {
        MimoServeClient(host: host, port: port)
    }

    // MARK: - path

    @Test("path: для всех эндпоинтов")
    func paths() {
        #expect(MimoEndpoint.health.path == "/global/health")
        #expect(MimoEndpoint.projectCurrent.path == "/project/current")
        #expect(MimoEndpoint.sessions.path == "/experimental/session")
        #expect(MimoEndpoint.sessionStatus("s1").path == "/session/status/s1")
        #expect(MimoEndpoint.configProviders.path == "/config/providers")
        #expect(MimoEndpoint.fileContent("/a").path == "/file/content")
        #expect(MimoEndpoint.fileStatus("/a").path == "/file/status")
        #expect(MimoEndpoint.syncStart.path == "/sync/start")
        #expect(MimoEndpoint.syncReplay.path == "/sync/replay")
        #expect(MimoEndpoint.syncHistory.path == "/sync/history")
        #expect(MimoEndpoint.vcsDiff(directory: nil, mode: .git).path == "/vcs/diff")
        #expect(MimoEndpoint.globalConfig.path == "/global/config")
        #expect(MimoEndpoint.createSession.path == "/session")
        #expect(MimoEndpoint.sessionMessages("s1").path == "/session/s1/message")
        #expect(MimoEndpoint.sessionMessagesPage("s1", limit: 20).path == "/session/s1/message")
        #expect(MimoEndpoint.sessionPrompt("s1").path == "/session/s1/message")
        #expect(MimoEndpoint.sessionAbort("s1").path == "/session/s1/abort")
        #expect(MimoEndpoint.questionReply("r1").path == "/question/r1/reply")
    }

    // MARK: - method

    @Test("method: POST для мутаций, GET для остальных")
    func methods() {
        #expect(MimoEndpoint.health.method == "GET")
        #expect(MimoEndpoint.syncStart.method == "POST")
        #expect(MimoEndpoint.createSession.method == "POST")
        #expect(MimoEndpoint.sessionPrompt("s").method == "POST")
        #expect(MimoEndpoint.sessionAbort("s").method == "POST")
        #expect(MimoEndpoint.questionReply("r").method == "POST")
        #expect(MimoEndpoint.sessions.method == "GET")
        #expect(MimoEndpoint.sessionMessages("s").method == "GET")
    }

    // MARK: - queryItems

    @Test("queryItems: fileContent/fileStatus/vcsDiff/page")
    func queryItemsCases() {
        #expect(MimoEndpoint.fileContent("/tmp/f.txt").queryItems() == [URLQueryItem(name: "path", value: "/tmp/f.txt")])
        #expect(MimoEndpoint.fileStatus("/tmp/f.txt").queryItems() == [URLQueryItem(name: "path", value: "/tmp/f.txt")])
        #expect(MimoEndpoint.vcsDiff(directory: nil, mode: .git).queryItems() == [URLQueryItem(name: "mode", value: "git")])
        #expect(MimoEndpoint.vcsDiff(directory: "/p", mode: .branch).queryItems() == [
            URLQueryItem(name: "mode", value: "branch"),
            URLQueryItem(name: "directory", value: "/p"),
        ])
        #expect(MimoEndpoint.sessionMessagesPage("s1", limit: 30).queryItems() == [URLQueryItem(name: "limit", value: "30")])
        #expect(MimoEndpoint.health.queryItems() == nil)
    }

    // MARK: - url(for:)

    @Test("url(for:): корректный URL с query")
    func urlBuilding() {
        let url = client().url(for: .fileContent("/tmp/f.txt"))
        #expect(url.absoluteString.hasPrefix("http://127.0.0.1:4567/file/content"))
        #expect(url.absoluteString.contains("path="))
        let q = client().url(for: .sessionMessagesPage("s1", limit: 5))
        #expect(q.absoluteString == "http://127.0.0.1:4567/session/s1/message?limit=5")
        let plain = client().url(for: .health)
        #expect(plain.absoluteString == "http://127.0.0.1:4567/global/health")
    }

    // MARK: - VcsDiffMode / MimoServeError

    @Test("VcsDiffMode: rawValue")
    func vcsMode() {
        #expect(VcsDiffMode.git.rawValue == "git")
        #expect(VcsDiffMode.branch.rawValue == "branch")
    }

    @Test("MimoServeError: описания")
    func errorDescriptions() {
        #expect(MimoServeError.httpError(statusCode: 500, message: "boom").errorDescription == "HTTP error 500: boom")
        #expect(MimoServeError.httpError(statusCode: 500).errorDescription == "HTTP error 500")
        #expect(MimoServeError.connectionFailed.errorDescription == "Connection failed")
        #expect(MimoServeError.sessionBusy.errorDescription?.contains("busy") == true)
        #expect(MimoServeError.emptyResponse.errorDescription != nil)
        #expect(MimoServeError.decodingError(CocoaError(.coderInvalidValue)).errorDescription?.contains("Decoding error") == true)
    }
}
