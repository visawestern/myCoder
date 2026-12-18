import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

extension OpenCodeServeClientFlowTests {
    @Test("OpenCode: 429 и 503 перед приёмом, статусы на паузах и один принятый запрос")
    func retryBeforeAcceptance() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 429, data: data(#"{"retry_after":86400}"#)),
            Response(status: 503, data: Data()),
            Response(status: 204, data: Data())
        ])
        var notices: [TimeInterval] = []
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
            transport: transport, events: ScriptedEvents([
                #"data: {"type":"message.part.delta","properties":{"sessionID":"s","messageID":"a","field":"text","delta":"ok"}}"#,
                #"data: {"type":"session.idle","properties":{"sessionID":"s"}}"#
            ]),
            sleep: { _ in }, jitter: { 0 }, onStatus: { notices.append($0.delaySeconds) })
        #expect(result.content == "ok")
        #expect(notices == [5, 10, 5])
        #expect(await transport.urls().count == 3)
    }

    @Test("OpenCode: обрыв после принятого POST, прежний и незавершённый ответы пропускаются")
    func recoverWithoutDuplicate() async throws {
        let transport = ScriptedTransport(posts: [Response(status: 204, data: Data())], gets: [
            Response(status: 200, data: data(#"[{"info":{"role":"assistant","parentID":"old","finish":"stop"},"parts":[{"type":"text","text":"stale"}]}]"#)),
            Response(status: 200, data: data(#"[{"info":{"role":"assistant","parentID":"msg_current"},"parts":[{"type":"text","text":"partial"}]}]"#)),
            Response(status: 200, data: data(#"[{"info":{"role":"assistant","parentID":"msg_current","finish":"stop"},"parts":[{"type":"text","text":"complete"}]}]"#))
        ])
        var snapshots: [String] = []
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
            messageID: "msg_current", transport: transport, events: ScriptedEvents([
                #"data: {"type":"message.part.delta","properties":{"sessionID":"s","messageID":"a","field":"text","delta":"part"}}"#
            ]), sleep: { _ in }, onUpdate: { snapshots.append($0) })
        #expect(snapshots == ["part"])
        #expect(result.content == "complete")
        #expect(await transport.urls() == ["http://h/session/s/prompt_async"])
        #expect(await transport.getURLs.count == 3)
    }

    @Test("OpenCode: отсутствие prompt_async допускает блокирующую отправку в той же сессии")
    func unsupportedAsyncEndpoint() async throws {
        let transport = ScriptedTransport(posts: [
            Response(status: 200, data: data(#"{"id":"s"}"#)),
            Response(status: 405, data: Data()),
            Response(status: 200, data: data(#"{"parts":[{"type":"text","text":"ok"}]}"#))
        ])
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: nil,
            transport: transport, events: ScriptedEvents([]), sleep: { _ in throw CancellationError() })
        #expect(result.content == "ok")
        #expect(await transport.urls() == ["http://h/session", "http://h/session/s/prompt_async", "http://h/session/s/message"])
    }

    @Test("OpenCode: Стоп во время ожидания результата прекращает и GET, и POST")
    func stopAfterAcceptance() async throws {
        let transport = ScriptedTransport(posts: [Response(status: 204, data: Data())], gets: [nil])
        await #expect(throws: CancellationError.self) {
            _ = try await OpenCodeServeClient.retryingTurn(
                baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
                transport: transport, events: ScriptedEvents([]), sleep: { _ in throw CancellationError() })
        }
        #expect(await transport.urls().count == 1)
        #expect(await transport.getURLs.count == 1)
    }
}

extension ACPTransportTests {
    @Test("ACP: пустой HTTP 200 требует повтора и уведомления")
    func retryEmptyCompletion() async throws {
        var attempts = 0
        var notices: [Int] = []
        let response = try await ACPClient.retryingCompletion(
            sleep: { _ in }, jitter: { 0 }, onStatus: { notices.append($0.nextAttempt) }
        ) {
            attempts += 1
            guard attempts <= 2 else { throw CancellationError() }
            let text = attempts == 1 ? "   " : "OK"
            let json = """
            {"id":"c","object":"chat.completion","created":1,"model":"m",
             "choices":[{"index":0,"message":{"role":"assistant","content":"\(text)"}}]}
            """
            return try JSONDecoder().decode(ACPChatResponse.self, from: Data(json.utf8))
        }
        #expect(response.choices.first?.message.content == "OK")
        #expect(notices == [2])
    }
}
