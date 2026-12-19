import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Книга, п. 2.1: на провайдере с нативными tools вызовы приходят структурой.
/// Фрагменты аргументов двух вызовов склеиваются, каждый вызов исполняется
/// ровно один раз, текстовый блок того же ответа не исполняется повторно, а
/// ремонт текстовых вызовов не вызывается ни разу. Ремонт остаётся только
/// провайдеру без tools.
@Suite("Нативные вызовы без текстового ремонта (2.1)")
struct NativeToolNoRepairTests {
    /// Подставной провайдер: по хосту отдаёт заданные ответы по очереди.
    private final class ScriptedProvider: URLProtocol {
        private static let script = Mutex<[String: [Data]]>([:])

        static func register(host: String, bodies: [Data]) {
            script.withLock { $0[host] = bodies }
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".native-norepair.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let host = request.url?.host ?? ""
            let body = Self.script.withLock { script -> Data in
                guard var bodies = script[host], !bodies.isEmpty else { return Data() }
                let first = bodies.removeFirst()
                script[host] = bodies.isEmpty ? [first] : bodies
                return first
            }
            guard let url = request.url,
                  let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "text/event-stream"]) else { return }
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private final class CountingExecutor: TurnToolExecuting, Sendable {
        let calls = Mutex<[WebToolCall]>([])
        func execute(_ call: WebToolCall) async -> String {
            calls.withLock { $0.append(call) }
            return "ok: \(call.name)"
        }
    }

    private final class CountingRepairer: TurnToolCallRepairing, Sendable {
        let responses = Mutex<[String]>([])
        let answer: [WebToolCall]
        init(answer: [WebToolCall] = []) { self.answer = answer }
        func repair(response: String, finishReason: String?, conversation: [DirectChatMessage]) async -> [WebToolCall] {
            let first = responses.withLock { seen -> Bool in
                seen.append(response)
                return seen.count == 1
            }
            return first ? answer : []
        }
    }

    private struct AllowAll: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    /// Скриптованный транспорт текстового провайдера: по ответу на запрос.
    private final class TextTransport: ChatTransport, Sendable {
        let replies: Mutex<[(String, String?)]>
        init(_ replies: [(String, String?)]) { self.replies = Mutex(replies) }
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let reply = replies.withLock { list -> (String, String?) in
                list.count > 1 ? list.removeFirst() : (list.first ?? ("", "stop"))
            }
            return AsyncThrowingStream { continuation in
                continuation.yield(.text(reply.0))
                continuation.yield(.finish(reason: reply.1))
                continuation.finish()
            }
        }
    }

    private static func sse(_ lines: [String]) -> Data {
        Data((lines.map { "data: " + $0 } + ["data: [DONE]", ""]).joined(separator: "\n\n").utf8)
    }

    @Test("Два вызова фрагментами: каждый исполнен один раз, дубль в тексте и ремонт не срабатывают")
    func fragmentedNativeCallsRunOnce() async throws {
        let host = "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).native-norepair.test"
        let fence = #"Читаю.\n```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"a.swift\"}}\n```"#
        ScriptedProvider.register(host: host, bodies: [
            Self.sse([
                #"{"choices":[{"delta":{"content":"\#(fence)"}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","type":"function","function":{"name":"read_file","arguments":"{\"pa"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"c2","type":"function","function":{"name":"list_dir","arguments":"{\"path\":"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"th\":\"a.swift\"}"}}]}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"\".\"}"}}]},"finish_reason":"tool_calls"}]}"#
            ]),
            Self.sse([#"{"choices":[{"delta":{"content":"Готово."},"finish_reason":"stop"}]}"#])
        ])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedProvider.self]
        let session = URLSession(configuration: config)
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session,
            fallbackTransport: URLSessionDirectChatTransport(session: session))
        let executor = CountingExecutor()
        let repairer = CountingRepairer()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: AllowAll(), repairer: repairer)
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "прочитай a.swift и папку")],
                        model: "m", tools: WebToolNativeSchema.tools(for: [.readFile, .listDir])),
            maxIterations: 4) { _ in }
        let calls = executor.calls.withLock { $0 }
        #expect(calls.map(\.name) == ["read_file", "list_dir"], "\(calls)")
        #expect(calls.first?.arguments["path"] == "a.swift")
        #expect(calls.last?.arguments["path"] == ".")
        #expect(repairer.responses.withLock { $0.isEmpty }, "ремонт не вызывается в нативном ходе")
    }

    @Test("Нативные вызовы и текстовый блок одного ответа: исполняются только нативные")
    func nativeWinsOverText() {
        let native = [NativeToolCall(id: "c1", name: "list_dir", arguments: #"{"path":"."}"#)]
        let content = "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"a.swift\"}}\n```"
        #expect(TransportToolCalls.resolve(native: native, content: content, finishReason: "tool_calls") == native)
        let text = TransportToolCalls.resolve(native: [], content: content, finishReason: "stop")
        #expect(text.map(\.name) == ["read_file"])
        #expect(TransportToolCalls.resolve(native: [], content: content, finishReason: "length").isEmpty)
    }

    @Test("Провайдер без tools: ремонт даёт вызов, он исполняется один раз; обрыв лимитом не ремонтируется")
    func textProviderStillRepairs() async throws {
        let announced = "Сейчас создам файл a.txt."
        let transport = TextTransport([(announced, "stop"), ("Файл создан.", "stop")])
        let executor = CountingExecutor()
        let repairer = CountingRepairer(answer: [
            WebToolCall(name: "write_file", arguments: ["path": "a.txt", "content": "x"])
        ])
        let engine = TurnEngine(transport: transport, executor: executor, approvals: AllowAll(), repairer: repairer)
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "создай a.txt")],
                        model: "m", toolMessageStyle: .text),
            maxIterations: 4) { _ in }
        #expect(executor.calls.withLock { $0.map(\.name) } == ["write_file"])
        #expect(repairer.responses.withLock { $0.first } == announced)

        let cut = CountingRepairer(answer: [WebToolCall(name: "write_file", arguments: ["path": "b.txt"])])
        let cutEngine = TurnEngine(
            transport: TextTransport([("```tool\n{\"name\":\"write_file\"", "length"), ("Готово.", "stop")]),
            executor: CountingExecutor(), approvals: AllowAll(), repairer: cut)
        try await cutEngine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "создай b.txt")],
                        model: "m", toolMessageStyle: .text),
            maxIterations: 4) { _ in }
        #expect(cut.responses.withLock { !$0.contains { $0.hasPrefix("```tool") } },
                "ответ, оборванный лимитом, ремонту не отдаётся")
    }
}
