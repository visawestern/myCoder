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

extension OpenCodeServeClientFlowTests {
    private func serveDelta(_ text: String) -> String {
        let event: [String: Any] = ["type": "message.part.delta", "properties": [
            "sessionID": "s", "messageID": "a", "field": "text", "delta": text
        ]]
        return "data: " + String(decoding: json(event), as: UTF8.self)
    }

    private func servePart(_ id: String, tool: String = "write", status: String,
                           raw: String = "", input: [String: String] = [:], session: String = "s") -> String {
        let part: [String: Any] = [
            "type": "tool", "sessionID": session, "messageID": "a", "callID": id, "tool": tool,
            "state": ["status": status, "raw": raw, "input": input] as [String: Any]
        ]
        let event: [String: Any] = ["type": "message.part.updated", "properties": ["part": part]]
        return "data: " + String(decoding: json(event), as: UTF8.self)
    }

    @Test("OpenCode: параллельные записи, снимки raw и input, завершение и ошибка")
    func serveNativeToolProgress() async throws {
        let transport = ScriptedTransport(posts: [Response(status: 204, data: Data())])
        let chunk = String(repeating: "я", count: 2048)
        let events = ScriptedEvents([
            servePart("one", status: "running", input: ["filePath": "foreign.txt"], session: "other"),
            servePart("one", status: "pending", raw: #"{"filePath":"one.md","content":"Я"#),
            servePart("two", tool: "edit", status: "running", input: ["filePath": "two.md", "newString": chunk]),
            servePart("one", status: "running", input: ["filePath": "one.md", "content": "Я😊"]),
            serveDelta("Ответ"),
            servePart("one", status: "completed"),
            servePart("two", tool: "edit", status: "error"),
            #"data: {"type":"session.idle","properties":{"sessionID":"s"}}"#
        ])
        var frames: [[StreamingToolCard]] = []
        var lines: [String] = []
        var text: [String] = []
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
            transport: transport, events: events, sleep: { _ in throw CancellationError() },
            onProgress: { _, cards, log in frames.append(cards); lines += log },
            onUpdate: { text.append($0) })
        #expect(result.content == "Ответ")
        #expect(text == ["Ответ"])
        #expect(frames.map { $0.map(\.bytes) } == [[2], [2, 4096], [6, 4096], [6, 4096], [4096], []])
        #expect(frames.first?.first?.target == "one.md")
        #expect(frames.first?.first?.preview == "Я")
        #expect(frames.dropLast().last?.first?.target == "two.md")
        #expect(lines == ["streaming edit_file: 4.0 KB"])
    }

    @Test("OpenCode: текстовые дельты растут до сигнала обрезки своей сессии")
    func serveTextToolLimit() async throws {
        let transport = ScriptedTransport(posts: [Response(status: 204, data: Data())])
        let start = "```tool write_file " + #"{"path":"note.md","content":"Я"#
        let events = ScriptedEvents([
            serveDelta(start),
            #"data: {"type":"message.updated","properties":{"info":{"sessionID":"other","role":"assistant","finish":"length"}}}"#,
            serveDelta("😊"),
            #"data: {"type":"message.updated","properties":{"info":{"sessionID":"s","role":"assistant","finish":"length"}}}"#,
            #"data: {"type":"session.idle","properties":{"sessionID":"s"}}"#
        ])
        var frames: [StreamingToolCard] = []
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
            transport: transport, events: events, sleep: { _ in throw CancellationError() },
            onProgress: { _, cards, _ in frames += cards })
        #expect(result.content == start + "😊")
        #expect(frames.map(\.bytes) == [2, 6, 6])
        #expect(frames.map(\.truncatedByLimit) == [false, false, true])
        #expect(frames.last?.target == "note.md")
        #expect(frames.last?.preview == "Я😊")
    }

    @Test("OpenCode: обрыв во время вызова снимает прогресс и восстанавливает текст без повторной отправки")
    func serveToolOnlyRecovery() async throws {
        let reply = #"[{"info":{"role":"assistant","parentID":"req","finish":"stop"},"parts":[{"type":"text","text":"recovered"}]}]"#
        let transport = ScriptedTransport(posts: [Response(status: 204, data: Data())], gets: [
            Response(status: 200, data: data(reply))
        ])
        let events = ScriptedEvents([servePart("one", status: "running", input: ["filePath": "pending.md"])])
        var frames: [[StreamingToolCard]] = []
        let result = try await OpenCodeServeClient.retryingTurn(
            baseURL: "http://h", headers: [:], modelID: "m", text: "hi", providerID: "p", sessionID: "s",
            messageID: "req", transport: transport, events: events, sleep: { _ in throw CancellationError() },
            onProgress: { _, cards, _ in frames.append(cards) })
        #expect(frames.map(\.count) == [1, 0])
        #expect(result.content == "recovered")
        #expect(await transport.urls().count == 1)
        #expect(await transport.getURLs.count == 1)
    }
}
