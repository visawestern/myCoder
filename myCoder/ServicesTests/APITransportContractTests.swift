import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// Одинаковые сценарии через TurnEngine и реальные адаптеры. Подменены
/// только HTTP-граница, часы тишины и действия пользователя с инструментом.
@MainActor
@Suite("2.2 · Контракт API-адаптеров")
struct APITransportContractTests {
    enum Route: String, CaseIterable, Sendable { case direct, rotating }
    enum FailedPayload: CaseIterable, Sendable { case empty, native, textTool }
    private typealias Provider = DirectChatStreamerSilenceTests.ScriptedSSEProtocol
    private typealias Step = DirectChatStreamerSilenceTests.Step

    private struct Gate: TurnApprovalGate {
        let verdict: TurnApprovalVerdict
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { verdict }
    }

    private final class Writer: TurnToolExecuting, Sendable {
        let files = SendableBox<[String]>([])
        let cancelFirst: Bool
        init(cancelFirst: Bool = false) { self.cancelFirst = cancelFirst }
        func execute(_ call: WebToolCall) async -> String {
            files.mutate { $0.append(call.arguments["path"] ?? "?") }
            if cancelFirst && files.value.count == 1 {
                withUnsafeCurrentTask { $0?.cancel() }
            }
            return "ok: wrote file"
        }
    }

    private let fixture = DirectChatStreamerSilenceTests()
    private let answer = "data: {\"choices\":[{\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n"
    private let request = TurnRequest(
        messages: [DirectChatMessage(role: "user", content: "test")], model: "primary",
        tools: WebToolNativeSchema.tools(for: [.writeFile]))

    private func engine(_ route: Route, host: String, responses: [[Step]],
                        writer: Writer, verdict: TurnApprovalVerdict = .allow,
                        clock: StreamSilenceClock = .live) -> TurnEngine {
        Provider.register(host: host, responses: responses)
        let url = "http://\(host)/v1"
        let transport: ChatTransport
        switch route {
        case .direct:
            transport = DirectChatStreamTransport(
                baseURL: url, apiKey: nil, session: fixture.session(), silenceClock: clock)
        case .rotating:
            let targets = ["primary", "backup"].map {
                RotationTarget(providerID: "contract", baseURL: url, apiKey: nil, model: $0)
            }
            transport = RotatingChatTransport(targets: targets, session: fixture.session(), silenceClock: clock)
        }
        return TurnEngine(transport: transport, executor: writer, approvals: Gate(verdict: verdict))
    }

    private func writes(_ names: [String], finish: String = "tool_calls") throws -> String {
        let calls: [[String: Any]] = names.enumerated().map { index, name in
            let args = NativeToolCall.jsonArguments(["path": name, "content": "value"])
            return ["index": index, "id": "id\(index)", "type": "function",
                    "function": ["name": "write_file", "arguments": args]]
        }
        let data = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["tool_calls": calls]]]])
        return "data: " + String(decoding: data, as: UTF8.self)
            + "\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"\(finish)\"}]}\n\ndata: [DONE]\n\n"
    }

    @Test("Одобрение и отказ возвращают ровно один результат модели", arguments: Route.allCases, [true, false])
    func approval(_ route: Route, _ allowed: Bool) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let writer = Writer()
        let turn = engine(route, host: host, responses: [[.send(try writes(["a.txt"]))], [.send(answer)]],
                          writer: writer, verdict: allowed ? .allow : .deny(reason: "user refused"))
        let events = SendableBox<[TurnEvent]>([])
        try await turn.run(request) { event in events.mutate { $0.append(event) } }
        #expect(writer.files.value == (allowed ? ["a.txt"] : []))
        let results = events.value.compactMap { event -> String? in
            if case .toolFinished("write_file", "id0", let result) = event { return result }
            return nil
        }
        #expect(results == [allowed ? "ok: wrote file" : "user refused"])
        let next = try #require(Provider.body(host: host, at: 1))
        #expect(next.contains(allowed ? "ok: wrote file" : "user refused"))
        #expect(events.value.filter { $0 == .requestStarted }.count == 2)
        #expect(events.value.last == .finished(finishReason: "stop"))
    }

    @Test("Лимит вывода не разрешает даже синтаксически полный вызов", arguments: Route.allCases)
    func cut(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let writer = Writer()
        let turn = engine(route, host: host, responses: [
            [.send(try writes(["cut.txt"], finish: "length"))], [.send(answer)]
        ], writer: writer)
        let events = SendableBox<[TurnEvent]>([])
        try await turn.run(request) { event in events.mutate { $0.append(event) } }
        #expect(writer.files.value.isEmpty)
        #expect(events.value.contains { event in
            guard case .toolProgress(let cards) = event else { return false }
            return cards.contains { $0.target == "cut.txt" && $0.truncatedByLimit }
        })
        #expect(Provider.requestCount(host: host) == 2)
        #expect(events.value.last == .finished(finishReason: "stop"))
    }

    @Test("Обрыв сокета сохраняет видимый префикс и не повторяет агентный запрос", arguments: Route.allCases)
    func reconnect(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let events = SendableBox<[TurnEvent]>([])
        let writer = Writer()
        let turn = engine(route, host: host, responses: [
            [.send(fixture.chunk("prefix ")), .waitUntil { events.value.contains(.text("prefix ")) },
             .fail(.networkConnectionLost)], [.send(answer)]
        ], writer: writer)
        do {
            try await turn.run(request) { event in events.mutate { $0.append(event) } }
            Issue.record("Partial agent response must stop without another POST")
        } catch is DirectStreamPartialReplyInterrupted {}
        #expect(events.value.compactMap { event -> String? in
            if case .text(let content) = event { return content }
            return nil
        }.last == "prefix ")
        #expect(!events.value.contains(.text("prefix OK")))
        #expect(!events.value.contains(.text("OK")))
        #expect(events.value.filter { $0 == .requestStarted }.count == 1)
        #expect(Provider.requestCount(host: host) == 1)
        #expect(Provider.body(host: host, at: 1) == nil)
        #expect(writer.files.value.isEmpty)
        #expect(!events.value.contains { if case .finished = $0 { return true }; return false })
    }

    @Test("Пустой обрыв повторяет исходное полное тело запроса", arguments: Route.allCases)
    func reconnectBeforeProgress(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let events = SendableBox<[TurnEvent]>([])
        let writer = Writer()
        let empty = #"data: {"choices":[{"delta":{"role":"assistant"}}]}"# + "\n\n"
        let turn = engine(route, host: host, responses: [[.send(empty)], [.send(answer)]], writer: writer)
        let completion = try await turn.run(request) { event in events.mutate { $0.append(event) } }
        #expect(completion == .finalAnswer)
        #expect(events.value.contains(.text("OK")))
        #expect(events.value.filter { $0 == .requestStarted }.count == 2)
        #expect(Provider.requestCount(host: host) == 2)
        let original = try #require(Provider.body(host: host, at: 0))
        let retry = try #require(Provider.body(host: host, at: 1))
        let originalJSON = try JSONSerialization.jsonObject(with: Data(original.utf8))
        let retryJSON = try JSONSerialization.jsonObject(with: Data(retry.utf8))
        let originalCanonical = try JSONSerialization.data(withJSONObject: originalJSON, options: .sortedKeys)
        let retryCanonical = try JSONSerialization.data(withJSONObject: retryJSON, options: .sortedKeys)
        #expect(originalCanonical == retryCanonical)
        #expect(!retry.contains(StreamContinuationLogic.continuationPrompt))
        #expect(writer.files.value.isEmpty)
        #expect(events.value.last == .finished(finishReason: "stop"))
    }

    @Test("Тишина даёт предупреждение, а не второй запрос", arguments: Route.allCases)
    func silence(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let events = SendableBox<[TurnEvent]>([])
        let turn = engine(route, host: host, responses: [[
            .send(fixture.chunk("before ")),
            .waitUntil { events.value.contains(.text("before ")) },
            .run { time.mutate { $0.addTimeInterval(11 * 60) } },
            .waitUntil { events.value.contains { if case .notice = $0 { return true }; return false } },
            .send(answer)
        ]], writer: Writer(), clock: fixture.virtualClock(time, ticks: SendableBox(0)))
        try await turn.run(request) { event in events.mutate { $0.append(event) } }
        let notices = events.value.compactMap { event -> String? in
            if case .notice(let text) = event { return text }
            return nil
        }
        #expect(notices.count == 1)
        #expect(notices.first?.contains("11:00") == true)
        #expect(events.value.contains(.text("before OK")))
        #expect(Provider.requestCount(host: host) == 1)
    }

    @Test("Оба адаптера сохраняют частичный текст с единственным предупреждением", arguments: Route.allCases)
    func partialText(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let events = SendableBox<[TurnEvent]>([])
        let writer = Writer()
        let error = "data: {\"error\":{\"message\":\"interrupted\"}}\n\n"
        let partial = fixture.chunk("Частичный ответ.") + error + error + "data: [DONE]\n\n"
        let turn = engine(route, host: host, responses: [[.send(partial)]], writer: writer)
        try await turn.run(request) { event in events.mutate { $0.append(event) } }
        let warning = L.t("The provider reported a stream error. The answer may be incomplete.")
        #expect(events.value.contains(.text("Частичный ответ.")))
        #expect(events.value.filter { $0 == .notice(warning) }.count == 1)
        #expect(Provider.requestCount(host: host) == 1)
        #expect(writer.files.value.isEmpty)
    }

    @Test("Ошибка SSE разрешает ротацию только до начала ответа; незавершённый вызов не повторяется",
          arguments: Route.allCases, FailedPayload.allCases)
    func streamError(_ route: Route, _ payload: FailedPayload) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let events = SendableBox<[TurnEvent]>([])
        let writer = Writer()
        let error = "data: {\"error\":{\"message\":\"rate limit exceeded\"}}\n\ndata: [DONE]\n\n"
        let partial: String
        switch payload {
        case .empty:
            partial = ""
        case .native:
            partial = try writes(["forbidden.txt"]).components(separatedBy: "\n\n")[0] + "\n\n"
        case .textTool:
            let text = #"<tool_call>{"name":"write_file","arguments":{"path":"forbidden.txt","content":"x"}}</tool_call>"#
            let frame = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": text]]]])
            partial = "data: " + String(decoding: frame, as: UTF8.self) + "\n\n"
        }
        let turn = engine(route, host: host, responses: [[.send(partial + error)], [.send(answer)]], writer: writer)
        do {
            try await turn.run(request) { event in events.mutate { $0.append(event) } }
            #expect(route == .rotating)
            #expect(payload == .empty)
            #expect(Provider.requestCount(host: host) == 2)
            #expect(events.value.filter { $0 == .requestStarted }.count == 2)
            let retry = try #require(Provider.body(host: host, at: 1))
            #expect(retry.contains("backup"))
            #expect(!retry.contains("forbidden.txt"))
            #expect(events.value.contains(.text("OK")))
            #expect(events.value.last == .finished(finishReason: "stop"))
        } catch let failure as DirectChatError {
            #expect(route == .direct)
            #expect(payload == .empty)
            #expect(failure == .http(status: 503, body: "rate limit exceeded"))
            #expect(Provider.requestCount(host: host) == 1)
            #expect(events.value.filter { $0 == .requestStarted }.count == 1)
            #expect(!events.value.contains { if case .finished = $0 { return true }; return false })
        } catch is DirectStreamContinuationRefused {
            #expect(payload != .empty)
            #expect(Provider.requestCount(host: host) == 1)
            #expect(Provider.body(host: host, at: 1) == nil)
            #expect(events.value.filter { $0 == .requestStarted }.count == 1)
            #expect(!events.value.contains(.text("OK")))
            #expect(!events.value.contains { if case .finished = $0 { return true }; return false })
        }
        #expect(!events.value.contains { if case .toolStarted = $0 { return true }; return false })
        #expect(!events.value.contains { if case .toolFinished = $0 { return true }; return false })
        #expect(writer.files.value.isEmpty)
    }

    @Test("Стоп при первой записи сохраняет её результат и не запускает вторую", arguments: Route.allCases)
    func stopDuringExecution(_ route: Route) async throws {
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let writer = Writer(cancelFirst: true)
        let turn = engine(route, host: host, responses: [
            [.send(try writes(["a.txt", "b.txt"]))], [.send(answer)]
        ], writer: writer)
        let events = SendableBox<[TurnEvent]>([])
        let request = self.request
        let task = Task {
            try await turn.run(request) { event in events.mutate { $0.append(event) } }
        }
        do {
            _ = try await task.value
            Issue.record("Ожидалась отмена")
        } catch is CancellationError {}
        #expect(writer.files.value == ["a.txt"])
        #expect(events.value.contains(.toolFinished(tool: "write_file", callID: "id0", result: "ok: wrote file")))
        #expect(!events.value.contains { if case .finished = $0 { return true }; return false })
        #expect(Provider.requestCount(host: host) == 1)
    }
}
