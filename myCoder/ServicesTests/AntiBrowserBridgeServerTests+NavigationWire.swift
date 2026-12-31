import Foundation
import Testing
@testable import MyCoderServices

extension AntiBrowserBridgeServerTests {
    private struct RequestRecord: Decodable, Equatable {
        let method: String
        let path: String
        let body: [String: String]
    }

    private func navigationRequests(_ server: Server) throws -> [RequestRecord] {
        let file = server.directory.appendingPathComponent("port.txt.calls")
        let log = try String(contentsOf: file, encoding: .utf8)
        return try log.split(separator: "\n").map { try JSONDecoder().decode(RequestRecord.self, from: Data($0.utf8)) }
    }

    @Test("First and subsequent navigation send one exact URL per visit")
    func navigate() async throws {
        let server = try startServer(mode: "wire")
        defer { stop(server) }
        let urls = ["https://example.test/first?escaped=%22%5C&next=1", "https://example.test/second"]
        let key = "chat|exact"
        let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: server.port)
        for url in urls { try await bridge.navigate(to: url) }
        let expected: [RequestRecord] = urls.flatMap { url in
            [.init(method: "POST", path: "/page/navigate", body: ["tab_key": key, "url": url]),
             .init(method: "POST", path: "/page/state", body: ["tab_key": key])]
        }
        #expect(try navigationRequests(server) == expected)
    }

    @Test("An explicit no_tab code recovers once without assigning the URL twice",
          arguments: ["nav-recover", "nav-recover-flat"])
    func navigateRecovery(mode: String) async throws {
        let server = try startServer(mode: mode)
        defer { stop(server) }
        let key = "chat|recover"
        let url = "https://example.test/owned"
        let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: server.port)
        try await bridge.navigate(to: url)
        let navigate = RequestRecord(method: "POST", path: "/page/navigate", body: ["tab_key": key, "url": url])
        let expected: [RequestRecord] = [
            navigate, .init(method: "POST", path: "/tabs", body: ["tab_key": key]),
            navigate, .init(method: "POST", path: "/page/state", body: ["tab_key": key])
        ]
        #expect(try navigationRequests(server) == expected)
    }

    @Test("navigate/to: неудачная навигация — ошибка")
    func navigateFailure() async throws {
        let server = try startServer(mode: "wire")
        defer { stop(server) }
        let bridge = AntiBrowserAutomationBridge(
            tabKey: "chat-1", apiPort: server.port, profileDir: nil)
        do {
            try await bridge.navigate(to: "http://broken.example")
            Issue.record("broken navigation unexpectedly succeeded")
        } catch {
            let nsError = error as NSError
            #expect(nsError.domain == "AntiBrowserBridge")
            #expect(nsError.code == 13)
        }
        let expected = RequestRecord(method: "POST", path: "/page/navigate",
                                     body: ["tab_key": "chat-1", "url": "http://broken.example"])
        #expect(try navigationRequests(server) == [expected])
    }

    @Test("A bad-request error mentioning no_tab does not recreate the tab")
    func unrelatedNavigationErrorDoesNotRecover() async throws {
        let server = try startServer(mode: "nav-bad-fail")
        defer { stop(server) }
        let key = "chat|exact"
        let url = "https://example.test/owned"
        let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: server.port)
        do {
            try await bridge.navigate(to: url)
            Issue.record("An explicit bad_request cannot be treated as tab recovery")
        } catch {
            let failure = AntiBrowserAutomationBridge.apiFailure(of: error)
            #expect(failure?.status == 400)
            #expect(failure?.engineCode == "bad_request")
        }
        let expected = RequestRecord(method: "POST", path: "/page/navigate",
                                     body: ["tab_key": key, "url": url])
        #expect(try navigationRequests(server) == [expected])
    }

    @Test("Navigation acknowledgment requires a genuine JSON true")
    func numericNavigationAcknowledgmentIsNotSuccess() async throws {
        let server = try startServer(mode: "nav-invalid-ack")
        defer { stop(server) }
        let key = "chat|exact"
        let url = "https://example.test/owned"
        let bridge = AntiBrowserAutomationBridge(tabKey: key, apiPort: server.port)
        do {
            try await bridge.navigate(to: url)
            Issue.record("A numeric acknowledgment cannot confirm a navigation")
        } catch {
            #expect((error as NSError).domain == "AntiBrowserBridge")
            #expect((error as NSError).code == 13)
        }
        let expected = RequestRecord(method: "POST", path: "/page/navigate",
                                     body: ["tab_key": key, "url": url])
        #expect(try navigationRequests(server) == [expected])
    }
}
