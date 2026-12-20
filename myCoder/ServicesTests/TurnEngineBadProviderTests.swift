import Testing
import Foundation
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 6.4: end-to-end сценарии «плохого» провайдера через
/// TurnEngine без UI. Фейковый OpenAI-совместимый транспорт (URLProtocol) +
/// настоящий исполнитель инструментов во временной папке.
@Suite("Плохой провайдер: сквозной цикл хода (книга, п. 6.4)")
struct TurnEngineBadProviderTests {

    private final class FakeProvider: URLProtocol {
        private static let lock = NSLock()
        private static var sequences: [String: [(status: Int, body: Data)]] = [:]
        private static var counts: [String: Int] = [:]

        static func register(host: String, responses: [(status: Int, body: Data)]) {
            lock.lock()
            sequences[host] = responses
            counts[host] = 0
            lock.unlock()
        }

        static func count(host: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            return counts[host] ?? 0
        }

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host?.hasSuffix(".mycoder.test") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let host = request.url?.host ?? ""
            Self.lock.lock()
            let responses = Self.sequences[host] ?? [(200, Data())]
            let index = Self.counts[host] ?? 0
            Self.counts[host] = index + 1
            Self.lock.unlock()
            let response = responses[min(index, responses.count - 1)]
            let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                       httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private struct AllowAll: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict { .allow }
    }

    private final class EventCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [TurnEvent] = []
        func add(_ event: TurnEvent) { lock.lock(); storage.append(event); lock.unlock() }
        var events: [TurnEvent] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    private func fakeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProvider.self]
        return URLSession(configuration: config)
    }

    private func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).mycoder.test"
    }

    private func root() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("engine-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// SSE одного ответа: куски контента и finish_reason.
    private func sse(_ chunks: [String], finish: String? = nil, done: Bool = true) -> Data {
        var out = ""
        for chunk in chunks {
            let payload = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": chunk]]]])
            out += "data: " + String(data: payload, encoding: .utf8)! + "\n\n"
        }
        if let finish {
            let payload = try! JSONSerialization.data(
                withJSONObject: ["choices": [["delta": [:], "finish_reason": finish]]])
            out += "data: " + String(data: payload, encoding: .utf8)! + "\n\n"
        }
        if done { out += "data: [DONE]\n\n" }
        return Data(out.utf8)
    }

    private func toolBlock(_ name: String, path: String, content: String) -> String {
        let args = try! JSONSerialization.data(withJSONObject: ["path": path, "content": content])
        let argsText = String(data: args, encoding: .utf8)!
        return "```tool\n{\"name\": \"\(name)\", \"args\": \(argsText)}\n```\n"
    }

    @Test("Аквариум: обрыв по лимиту, затем запись частями — файл на диске целиком")
    func aquariumWrittenInPartsAfterCut() async throws {
        let host = host()
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let full = (0..<240).map { "строка \($0) аквариума" }.joined(separator: "\n") + "\n"
        let firstPart = String(full.prefix(full.count / 2))
        let secondPart = String(full.dropFirst(full.count / 2))
        // Первый ответ оборван посреди write_file, второй пишет первую часть,
        // третий дописывает остаток, четвёртый заканчивает ход.
        FakeProvider.register(host: host, responses: [
            (200, sse([toolBlock("write_file", path: "aquarium.html", content: firstPart + "ОБРЫВ")],
                      finish: "length")),
            (200, sse([toolBlock("write_file", path: "aquarium.html", content: firstPart)], finish: "tool_calls")),
            (200, sse([toolBlock("append_file", path: "aquarium.html", content: secondPart)], finish: "tool_calls")),
            (200, sse(["готово"], finish: "stop")),
        ])
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(
                baseURL: "http://\(host)/v1", apiKey: nil, session: fakeSession()),
            executor: executor,
            approvals: AllowAll())
        let collector = EventCollector()
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "сделай аквариум")], model: "m"),
            maxIterations: 6
        ) { event in collector.add(event) }

        let written = try String(contentsOf: root.appendingPathComponent("aquarium.html"), encoding: .utf8)
        #expect(written == full)
        let events = collector.events
        #expect(events.contains { if case .toolFinished(_, _, let result) = $0 { return result.hasPrefix("ok") } else { return false } })
        #expect(events.last == .finished(finishReason: "stop"))
        let cuts = events.compactMap { event -> String? in
            guard case .notice(let note) = event, note.contains("aquarium.html") else { return nil }
            return note
        }
        #expect(cuts.count == 1)
        #expect(cuts.first?.contains("ОБРЫВ") == false)
        // Четыре запроса: обрыв, запись, дописывание, финал.
        #expect(FakeProvider.count(host: host) == 4)
    }

    @MainActor
    @Test("15.12: обрыв при 1024 токенах, тишина при повторе и восстановление аквариума без повторного исполнения")
    func aquariumRecoversAfterCutAndStall() async throws {
        typealias Provider = DirectChatStreamerSilenceTests.ScriptedSSEProtocol
        let fixture = DirectChatStreamerSilenceTests()
        let host = fixture.uniqueHost()
        defer { Provider.finish(host: host) }
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("aquarium.html")
        let time = SendableBox(Date(timeIntervalSince1970: 1_000_000))
        let events = SendableBox<[TurnEvent]>([])
        let earlyWrite = SendableBox(false)
        let first = "<html><body>" + String(repeating: "океан ", count: 480)
        let last = String(repeating: "риф ", count: 240) + "</body></html>"
        let prefix = "```tool\n" + #"{"name":"write_file","args":{"path":"aquarium.html","content":""#
        let partial = prefix + first
        Provider.register(host: host, responses: [
            // An open text block is continued byte-for-byte. The provider
            // resumes inside the content string, without a second opening fence.
            [.sendBytes(sse([prefix + String(first.prefix(32))], finish: "length"))],
            [.sendBytes(sse([String(first.dropFirst(32))], done: false)),
             .waitUntil { events.value.contains(.text(partial)) },
             .run { time.mutate { $0.addTimeInterval(11 * 60) } },
             .waitUntil { events.value.contains {
                 guard case .notice(let text) = $0 else { return false }
                 return text.contains("11:00")
             } },
             .run { earlyWrite.set(FileManager.default.fileExists(atPath: file.path)) },
             .sendBytes(sse(["\"}}\n```"], finish: "tool_calls"))],
            [.sendBytes(sse([toolBlock("append_file", path: "aquarium.html", content: last)], finish: "tool_calls"))],
            [.sendBytes(sse(["готово"], finish: "stop"))]
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(
                baseURL: "http://\(host)/v1", apiKey: nil, session: fixture.session(),
                silenceClock: fixture.virtualClock(time, ticks: SendableBox(0))),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowAll())
        try await engine.run(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "сделай аквариум")],
            model: "m", parameters: ModelCallParameters(maxTokens: 1024)), maxIterations: 6) { event in
            events.mutate { $0.append(event) }
        }
        let recorded = events.value
        let started = recorded.compactMap { event -> String? in
            guard case .toolStarted(let tool, _, _) = event else { return nil }
            return tool
        }
        let notices = recorded.compactMap { event -> String? in
            guard case .notice(let text) = event else { return nil }
            return text
        }
        #expect(notices.filter { $0.contains("aquarium.html") }.count == 1)
        #expect(notices.filter { $0.contains("11:00") }.count == 1)
        #expect(recorded.contains { event in
            guard case .console(let line) = event else { return false }
            return line.contains("11:00") && !line.contains("keep-alive")
        })
        #expect(!earlyWrite.value)
        #expect(started == ["write_file", "append_file"])
        #expect(try Data(contentsOf: file) == Data((first + last).utf8))
        #expect(recorded.last == .finished(finishReason: "stop"))
        #expect(Provider.requestCount(host: host) == 4)
        let body = try #require(Provider.body(host: host, at: 0))
        let request = try #require(JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])
        #expect(request["max_tokens"] as? Int == 1024)
    }

    @Test("Ошибка внутри SSE при HTTP 200 — ошибка хода, а не пустой успех")
    func errorInsideStream() async throws {
        let host = host()
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        FakeProvider.register(host: host, responses: [
            (200, Data("data: {\"error\":{\"message\":\"provider exploded\"}}\n\n".utf8)),
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(baseURL: "http://\(host)/v1", apiKey: nil, session: fakeSession()),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowAll())
        do {
            try await engine.run(TurnRequest(messages: [], model: "m")) { _ in }
            Issue.record("ожидалась ошибка провайдера")
        } catch {
            // Любая ошибка хода допустима: главное, что это не «пустой успех».
        }
    }

    @Test("429 квоты провайдера доходит как честная ошибка транспорта")
    func rateLimited() async throws {
        let host = host()
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        FakeProvider.register(host: host, responses: [
            (429, Data("{\"error\":{\"message\":\"rate limit exceeded\"}}".utf8)),
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(baseURL: "http://\(host)/v1", apiKey: nil, session: fakeSession()),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowAll())
        do {
            try await engine.run(TurnRequest(messages: [], model: "m")) { _ in }
            Issue.record("ожидалась ошибка 429")
        } catch let error as DirectChatError {
            guard case .http(let status, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(status == 429)
        }
    }

    @Test("[DONE] без finish_reason: обрыв JSON не доходит до исполнителя", arguments: [
        "openString", "missingBrace", "bareWrite", "native"
    ])
    func rejectsIncompleteCallWithoutFinishReason(_ variant: String) async throws {
        let host = host()
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let partial = #"{"name":"write_file","args":{"path":"broken.txt","content":"partial"#
        let response: Data
        switch variant {
        case "openString":
            response = sse(["```tool\n" + partial])
        case "missingBrace":
            response = sse(["```tool\n" + partial + "\"}\n```"])
        case "bareWrite":
            response = sse([partial + "\"\n}"])
        default:
            let function = ["name": "write_file", "arguments": #"{"path":"broken.txt","content":"partial"#]
            let delta = ["tool_calls": [["index": 0, "id": "call_1", "function": function] as [String: Any]]]
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["delta": delta]]])
            response = Data(("data: " + String(decoding: data, as: UTF8.self) + "\n\ndata: [DONE]\n\n").utf8)
        }
        FakeProvider.register(host: host, responses: [
            (200, response),
            (200, sse([toolBlock("write_file", path: "complete.txt", content: "complete")])),
            (200, sse(["done"], finish: "stop"))
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(baseURL: "http://\(host)/v1", apiKey: nil, session: fakeSession()),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowAll())
        let collector = EventCollector()
        try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 4) { collector.add($0) }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("broken.txt").path))
        let written = try String(contentsOf: root.appendingPathComponent("complete.txt"), encoding: .utf8)
        #expect(written == "complete")
        let starts = collector.events.filter { if case .toolStarted = $0 { return true } else { return false } }
        #expect(starts.count == 1)
        #expect(FakeProvider.count(host: host) == 3)
    }

    @Test("Нативный tool_calls исполняется движком и пишет файл")
    func nativeToolCall() async throws {
        let host = host()
        let root = try root()
        defer { try? FileManager.default.removeItem(at: root) }
        let chunks = [
            "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"write_file\",\"arguments\":\"{\\\"path\\\":\\\"native.txt\\\",\"}}]}}]}\n\ndata: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"content\\\":\\\"native body\\\"}\"}}]}}]}\n\ndata: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"done\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n",
        ]
        FakeProvider.register(host: host, responses: [
            (200, Data(chunks[0].utf8)),
            (200, Data(chunks[1].utf8)),
        ])
        let engine = TurnEngine(
            transport: DirectChatStreamTransport(baseURL: "http://\(host)/v1", apiKey: nil, session: fakeSession()),
            executor: ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess),
            approvals: AllowAll())
        let collector = EventCollector()
        try await engine.run(TurnRequest(messages: [], model: "m")) { collector.add($0) }
        let events = collector.events
        let start = try #require(events.firstIndex { event in
            if case .toolStarted = event { return true }
            return false
        })
        let progress = events[..<start].compactMap { event -> [StreamingToolCard]? in
            if case .toolProgress(let cards) = event { return cards }
            return nil
        }
        #expect(progress.first?.first?.target == "native.txt")
        #expect(progress.first?.first?.bytes == 0)
        #expect(progress.contains { $0.first?.preview == "native body" && $0.first?.bytes == 11 })
        #expect(progress.last?.isEmpty == true)
        let written = try String(contentsOf: root.appendingPathComponent("native.txt"), encoding: .utf8)
        #expect(written == "native body")
    }
}
