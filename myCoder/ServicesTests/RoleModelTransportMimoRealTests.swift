import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Реальная реализация `sendMimo` через DI-шов `mimoClientFactory` +
/// `MimoServeClient(session:)` (URLProtocol-фейк, без живой сети).
@Suite("Role transport — реальный mimo send", .serialized)
struct RoleModelTransportMimoRealTests {

    private final class FakeMimoProtocol: URLProtocol {
        private static let lock = NSLock()
        nonisolated(unsafe) static var phase = 0

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mimo.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.lock.lock()
            let current = Self.phase
            Self.phase += 1
            Self.lock.unlock()
            let body: String
            if request.url?.path.contains("session") == true && current == 0 {
                body = #"{"id":"s1","slug":"","projectID":"","directory":"","title":"t","version":"1.0","time":{"created":1,"updated":1}}"#
            } else {
                body = #"[{"info":{"role":"assistant","id":"m1"},"parts":[{"type":"text","text":"mimo answer"}]}]"#
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                                           httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct NoopTransport: DirectChatTransport {
        func post(url: String, headers: [String: String], body: Data) async -> (Int, Data)? { nil }
        func get(url: String, headers: [String: String]) async -> (Int, Data)? { nil }
    }

    @Test("send с mimo route — реальный client через инъецированную сессию")
    func realMimoSend() async throws {
        FakeMimoProtocol.phase = 0
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeMimoProtocol.self]
        let session = URLSession(configuration: config)
        let client = MimoServeClient(host: "test.mimo.test", port: 8765, session: session)

        let server = MimoProviderResponse(id: "srv-mimo", name: "Srv", models: [:])
        let context = RoleTransportContext(
            customProviders: [], localProviders: [], serverProviders: [server],
            serverConnected: true, webProviderIDs: [], serverPort: 8765, agentMode: .build
        )
        let executor = RoleRequestExecutor(
            context: context, directTransport: NoopTransport()
        )
        var executorWithClient = executor
        executorWithClient.mimoClientFactory = { client }

        let result = try await executorWithClient.send(
            role: .compaction,
            assignment: ModelAssignment(providerID: "srv-mimo", modelID: "m1"),
            input: "summarize"
        )
        #expect(result.text == "mimo answer")
    }
}
