import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Реальная реализация `sendACP` через DI-шов `acpClientFactory` +
/// `ACPClient(session:)` (URLProtocol-фейк, без живой сети).
@Suite("Role transport — реальный ACP send", .serialized)
struct RoleModelTransportACPRealTests {

    private final class FakeACPProtocol: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".acp.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let json = """
            {"id":"c1","object":"chat.completion","created":1,"model":"m","choices":[
              {"index":0,"message":{"role":"assistant","content":"acp answer"},"finish_reason":"stop"}
            ],"usage":{"prompt_tokens":5,"completion_tokens":3}}
            """
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(json.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct NoopTransport: DirectChatTransport {
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? { nil }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    @Test("send с acp route — реальный ACPClient через инъецированную сессию")
    func realACPSend() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeACPProtocol.self]
        let client = ACPClient(baseURL: URL(string: "https://test.acp.test/v1")!,
                               apiKey: "k", session: URLSession(configuration: config))

        let custom = CustomProvider(id: "acp-p", name: "ACP", type: .acp,
                                    baseURL: "https://test.acp.test",
                                    isEnabled: true, acpEnabled: true)
        let context = RoleTransportContext(
            customProviders: [custom], localProviders: [], serverProviders: [],
            serverConnected: false, webProviderIDs: [], serverPort: 0, agentMode: .build
        )
        var executor = RoleRequestExecutor(context: context, directTransport: NoopTransport())
        executor.acpClientFactory = { (_: String, _: String) in client }

        let result = try await executor.send(
            role: ModelRole.planning,
            assignment: ModelAssignment(providerID: "acp-p", modelID: "m"),
            input: "plan this"
        )
        #expect(result.text == "acp answer")
        #expect(result.usage?.inputTokens == 5)
        #expect(result.usage?.outputTokens == 3)
    }
}
