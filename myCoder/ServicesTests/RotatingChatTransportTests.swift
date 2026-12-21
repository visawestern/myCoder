import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 2.2/3.1: транспорт ротации в Services проверяется без UI.
@Suite("Транспорт ротации (книга 2.2/3.1)")
struct RotatingChatTransportTests {

    final class FakeProvider: URLProtocol {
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

    func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeProvider.self]
        return URLSession(configuration: config)
    }

    func host() -> String {
        "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).mycoder.test"
    }

    func sse(_ text: String, finish: String = "stop") -> Data {
        Data("""
        data: {"choices":[{"delta":{"content":"\(text)"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"\(finish)"}]}

        data: [DONE]

        """.utf8)
    }

    func collect(_ stream: AsyncThrowingStream<TransportEvent, Error>) async throws -> [TransportEvent] {
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        return events
    }

    @Test("Одна модель: текст, финал и сырые события доходят")
    func singleTargetStreamsText() async throws {
        let host = host()
        FakeProvider.register(host: host, responses: [(200, sse("ok"))])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")))
        #expect(events.contains(.text("ok")))
        #expect(events.contains(.finish(reason: "stop")))
        #expect(events.contains { if case .rawEvents = $0 { return true }; return false })
    }

    @Test("Reasoning отдаётся дельтой при накопительных обновлениях")
    func reasoningIsDelta() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"reasoning_content":"дум"}}]}

        data: {"choices":[{"delta":{"reasoning_content":"думаю"}}]}

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        let reasoning = events.compactMap { event -> String? in
            if case .reasoning(let chunk) = event { return chunk }
            return nil
        }
        #expect(reasoning == ["дум", "думаю"],
                "reasoning_content приходит дельтой, а транспорт отдаёт приращение накопительного текста")
    }

    @Test("Обрыв по лимиту: текстовый блок вызова не отдаётся")
    func cutByLimitYieldsNoTextCalls() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"content":"```tool\\n{\\"name\\": \\"write_file\\""},"finish_reason":"length"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains(.finish(reason: "length")))
        #expect(!events.contains { if case .toolCall = $0 { return true }; return false },
                "обрезанный блок нельзя исполнять")
    }

    @Test("Нативные tool_calls результата доходят событием")
    func nativeToolCallsArrive() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1","function":{"name":"read_file","arguments":"{\\"path\\":\\"a.swift\\"}"}}]}}]}

        data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains {
            if case .toolCall(let call) = $0 { return call.name == "read_file" }
            return false
        })
    }

    @Test("Usage провайдера доходит событием")
    func usageArrives() async throws {
        let host = host()
        let body = Data("""
        data: {"choices":[{"delta":{"content":"ok"}}]}

        data: {"choices":[],"usage":{"prompt_tokens":5,"completion_tokens":2,"total_tokens":7}}

        data: {"choices":[{"delta":{},"finish_reason":"stop"}]}

        data: [DONE]

        """.utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        #expect(events.contains { if case .usage = $0 { return true }; return false })
    }

    @Test("Лимит первой модели: переключение на вторую со служебной строкой")
    func rotationSwitchesOnLimit() async throws {
        let first = host()
        let second = host()
        FakeProvider.register(host: first, responses: [(429, Data("rate limit".utf8))])
        FakeProvider.register(host: second, responses: [(200, sse("second answer"))])
        let transport = RotatingChatTransport(targets: [
            RotationTarget(providerID: "p1", baseURL: "http://\(first)/v1", apiKey: nil, model: "model-one"),
            RotationTarget(providerID: "p2", baseURL: "http://\(second)/v1", apiKey: nil, model: "model-two"),
        ], session: session())
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "model-one")))
        #expect(events.contains(.text("second answer")))
        let confirmedOrigins = events.compactMap { event -> ToolCallRepairSource? in
            if case .repairResponseOrigin(let source) = event { return source }
            return nil
        }
        #expect(confirmedOrigins == [ToolCallRepairSource(providerID: "p2", modelID: "model-two")])
        #expect(events.last == .finish(reason: "stop"))
        #expect(events.contains {
            if case .notice(let text) = $0 {
                return text.contains("model-one") && text.contains("model-two")
            }
            return false
        })
    }

    @MainActor
    @Test("1.8: a backup added while the first request is in flight takes over after 429")
    func backupAddedDuringFirstRequest() async throws {
        let first = host()
        let second = host()
        let a = RotationTarget(providerID: first, baseURL: "http://\(first)/v1", apiKey: nil, model: "A")
        let b = RotationTarget(providerID: second, baseURL: "http://\(second)/v1", apiKey: nil, model: "B")
        FakeProvider.register(host: first, responses: [(429, Data("rate limit".utf8)), (200, sse("stale"))])
        FakeProvider.register(host: second, responses: [(200, sse("backup"))])
        let store = ModelCooldownStore()
        let transport = RotatingChatTransport(
            targets: [a], currentTargets: { FakeProvider.count(host: first) > 0 ? [a, b] : [a] },
            session: session(), cooldowns: store)
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: a.model)))
        #expect(events.contains(.text("backup")))
        #expect(FakeProvider.count(host: first) == 1)
        #expect(FakeProvider.count(host: second) == 1)
        #expect(store.cooldownReason(for: a.key) == .rateLimited)
    }

    @MainActor
    @Test("1.8: изменение порядка B/C между запросами одного хода учитывает паузу A")
    func reorderDuringTurn() async throws {
        let hosts = [host(), host(), host()]
        let targets = hosts.map { RotationTarget(providerID: $0, baseURL: "http://\($0)/v1", apiKey: nil, model: $0) }
        FakeProvider.register(host: hosts[0], responses: [(429, Data("rate limit".utf8))])
        FakeProvider.register(host: hosts[1], responses: [(200, sse("B"))])
        FakeProvider.register(host: hosts[2], responses: [(200, sse("C"))])
        var order = targets
        var reasons: [RotationSwitchReason] = []
        let transport = RotatingChatTransport(targets: targets, currentTargets: { order }, session: session(),
            onSwitch: { _, _, reason in reasons.append(reason) })
        let request = TurnRequest(messages: [], model: hosts[0])
        let first = try await collect(transport.stream(request))
        #expect(first.contains(.text("B")))
        order.swapAt(1, 2)
        let next = try await collect(transport.stream(request))
        #expect(next.contains(.text("C")))
        #expect(reasons == [.limit, .priority])
        #expect(hosts.map { FakeProvider.count(host: $0) } == [1, 1, 1])
    }

    @Test("Ход помнит резервную модель: следующий запрос проверяет приоритетную и объявляет возврат после её ответа (п. 1.8)")
    func nextRequestReturnsToPrimary() async throws {
        let first = host()
        let second = host()
        FakeProvider.register(host: first, responses: [(429, Data("rate limit".utf8)), (200, sse("first is back"))])
        FakeProvider.register(host: second, responses: [(200, sse("second answer"))])
        let primary = RotationTarget(providerID: first, baseURL: "http://\(first)/v1", apiKey: nil, model: "model-one")
        let cooldowns = ModelCooldownStore()
        let transport = RotatingChatTransport(targets: [
            primary,
            RotationTarget(providerID: second, baseURL: "http://\(second)/v1", apiKey: nil, model: "model-two"),
        ], session: session(), cooldowns: cooldowns)
        let request = TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "model-one")
        let firstEvents = try await collect(transport.stream(request))
        #expect(firstEvents.contains(.text("second answer")))
        // Пауза приоритетной модели кончилась: это ещё не смена, а проверка.
        cooldowns.setCooldown(primary.key, until: Date())
        #expect(cooldowns.availability(for: primary.key, now: Date()) != .working)
        let notices = try await collect(transport.stream(request)).compactMap { event -> String? in
            if case .notice(let text) = event { return text }
            return nil
        }
        let checking = notices.firstIndex { $0.contains("model-one") && !$0.contains("model-two") }
        let returned = notices.firstIndex { $0.contains("model-one") && $0.contains("model-two") }
        #expect(checking != nil && returned != nil, "проверка и возврат видны в чате: \(notices)")
        if let checking, let returned {
            #expect(checking < returned, "возврат объявлен только после ответа приоритетной модели")
        }
        #expect(cooldowns.availability(for: primary.key, now: Date()) == .working)
        #expect(FakeProvider.count(host: second) == 1, "второй запрос не ушёл на резервную")
    }

    @Test("SSE-откат: completion с текстовым вызовом даёт toolCall и строку в консоль")
    func fallbackKeepsToolCalls() async throws {
        let host = host()
        let completion = """
        {"choices":[{"message":{"role":"assistant","content":"```tool\\n{\\"name\\": \\"read_file\\", \\"args\\": {\\"path\\": \\"a.swift\\"}}\\n```"}}]}
        """
        FakeProvider.register(host: host, responses: [
            (400, Data("stream not supported".utf8)),
            (200, Data(completion.utf8)),
        ])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session(),
            fallbackTransport: URLSessionDirectChatTransport(session: session()))
        let events = try await collect(transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")))
        #expect(events.contains {
            if case .toolCall(let call) = $0 { return call.name == "read_file" }
            return false
        }, "вызов из completion-отката обязан дойти до движка")
        #expect(events.contains {
            if case .console(let line) = $0 { return line.contains("completion fallback") }
            return false
        })
    }
}

extension RotatingChatTransportTests {
    @Test("Обрезанный нативный вызов показывает путь, байты и обрыв, но не успешную запись")
    func nativeCutProgress() async throws {
        let host = host()
        let function = ["name": "write_file", "arguments": #"{"path":"cut.txt","content":"абв"#]
        let call: [String: Any] = ["index": 0, "id": "call1", "function": function]
        let data = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["tool_calls": [call]]]]])
        let end = #"data: {"choices":[{"delta":{},"finish_reason":"length"}]}"#
        let body = Data(("data: " + String(decoding: data, as: UTF8.self) + "\n\n" + end + "\n\ndata: [DONE]\n\n").utf8)
        FakeProvider.register(host: host, responses: [(200, body)])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        let progress = events.compactMap { event -> StreamingToolCard? in
            if case .toolProgress(let cards) = event { return cards.first }
            return nil
        }
        #expect(progress.first?.target == "cut.txt")
        #expect(progress.first?.bytes == 6)
        #expect(progress.last?.truncatedByLimit == true)
        #expect(events.last == .finish(reason: "length"))
    }

    @Test("Текстовый write_file показывает карточку, одно событие 4 КиБ и смену на вызов")
    func textProgressAndConsole() async throws {
        let host = host()
        let start = "```tool\n" + #"{"name":"write_file","args":{"path":"a.md","content":""#
        let content = String(repeating: "x", count: 4096)
        let pieces = [start + content, "done\"}}\n```"]
        var stream = ""
        for piece in pieces {
            let payload = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": piece]]]])
            stream += "data: " + String(decoding: payload, as: UTF8.self) + "\n\n"
        }
        stream += "data: [DONE]\n\n"
        FakeProvider.register(host: host, responses: [(200, Data(stream.utf8))])
        let transport = RotatingChatTransport(
            targets: [RotationTarget(providerID: "p", baseURL: "http://\(host)/v1", apiKey: nil, model: "m")],
            session: session())
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: "m")))
        let cards = events.compactMap { event -> [StreamingToolCard]? in
            if case .toolProgress(let cards) = event { return cards }
            return nil
        }
        #expect(cards.first?.first?.target == "a.md")
        #expect(cards.first?.first?.bytes == 4096)
        #expect(cards.last?.isEmpty == true)
        #expect(events.filter { $0 == .console("streaming write_file: 4.0 KB") }.count == 1)
        #expect(events.contains { if case .toolCall(let call) = $0 { return call.name == "write_file" }; return false })
    }
}

extension RotatingChatTransportTests {
    private enum RouteEdit: String, CaseIterable, Sendable {
        case removed, disabled, newAddress, stop
    }

    @MainActor
    private final class DispatchCatalog {
        let primary: RotationTarget
        let backup: RotationTarget
        var records: [CustomProvider]
        var pickedProviderID: String
        let health = ProviderHealthStore()
        var reports: [ProviderHealthReport] = []
        var checks = 0
        var updateAt: Int?
        var applyEdit: (() -> Void)?

        init(primary: RotationTarget, backup: RotationTarget) {
            self.primary = primary
            self.backup = backup
            self.pickedProviderID = primary.providerID
            self.records = [primary, backup].map {
                CustomProvider(id: $0.providerID, name: $0.providerID, type: .openAI,
                               baseURL: $0.baseURL, requiresAPIKey: false)
            }
        }

        func authorize(_ target: RotationTarget) throws {
            checks += 1
            if checks == updateAt { applyEdit?() }
            try DirectRequestDispatch.validate(primary, custom: records, local: [])
            try DirectRequestDispatch.validate(target, custom: records, local: [])
        }
    }

    @MainActor
    private func dispatchFixture() -> DispatchCatalog {
        DispatchCatalog(
            primary: RotationTarget(providerID: UUID().uuidString, baseURL: "http://\(host())/v1",
                                    apiKey: nil, model: "shared-model"),
            backup: RotationTarget(providerID: UUID().uuidString, baseURL: "http://\(host())/v1",
                                   apiKey: nil, model: "shared-model"))
    }

    @MainActor
    private func routeTransport(_ catalog: DispatchCatalog, cooldowns: ModelCooldownStore = ModelCooldownStore()) -> RotatingChatTransport {
        let fake = session()
        return RotatingChatTransport(
            targets: [catalog.primary, catalog.backup],
            currentTargets: { [catalog.backup] },
            authorizeTarget: { try catalog.authorize($0) },
            onProviderHealth: { report in
                catalog.reports.append(report)
                catalog.health.record(report)
            },
            session: fake,
            fallbackTransport: URLSessionDirectChatTransport(session: fake),
            cooldowns: cooldowns)
    }

    @MainActor
    @Test("Picker changes while Direct prepares; captured account wins over a same-named model")
    func pickerDoesNotReroute() async throws {
        let catalog = dispatchFixture()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        FakeProvider.register(host: a, responses: [(200, sse("A"))])
        FakeProvider.register(host: b, responses: [(200, sse("B"))])
        catalog.updateAt = 2
        catalog.applyEdit = { [weak catalog] in catalog?.pickedProviderID = catalog?.backup.providerID ?? "" }
        let transport = routeTransport(catalog)
        let events = try await collect(transport.stream(TurnRequest(messages: [], model: catalog.primary.model)))
        #expect(catalog.pickedProviderID == catalog.backup.providerID)
        #expect(catalog.health.state(for: catalog.primary.providerID) == .ok)
        #expect(catalog.health.state(for: catalog.backup.providerID) == nil)
        #expect(events.contains(.text("A")))
        #expect(events.filter { $0 == .requestStarted }.count == 1)
        let started = try #require(events.firstIndex(of: .requestStarted))
        let answer = try #require(events.firstIndex(of: .text("A")))
        #expect(started < answer)
        #expect(FakeProvider.count(host: a) == 1)
        #expect(FakeProvider.count(host: b) == 0)
    }

    @MainActor
    @Test("A limited primary and a healthy backup retain their own results, then A recovers")
    func healthFollowsPhysicalTarget() async throws {
        let catalog = dispatchFixture()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        FakeProvider.register(host: a, responses: [(429, Data("rate limit".utf8)), (200, sse("A"))])
        FakeProvider.register(host: b, responses: [(200, sse("B"))])
        let request = TurnRequest(messages: [], model: catalog.primary.model)
        let rotated = try await collect(routeTransport(catalog).stream(request))
        #expect(rotated.contains(.text("B")))
        let primaryHealth = try #require(catalog.health.state(for: catalog.primary.providerID))
        guard case .limited = primaryHealth else {
            Issue.record("Primary should be limited")
            return
        }
        #expect(catalog.health.state(for: catalog.backup.providerID) == .ok)
        let recovered = try await collect(routeTransport(catalog).stream(request))
        #expect(recovered.contains(.text("A")))
        #expect(catalog.health.state(for: catalog.primary.providerID) == .ok)
    }

    @MainActor
    @Test("Late 429 of A after the picker moved to B stays with A; the next A success clears it")
    func lateLimitStaysWithDispatchedProvider() async throws {
        let catalog = dispatchFixture()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        FakeProvider.register(host: a, responses: [(429, Data("rate limit".utf8)), (200, sse("A"))])
        FakeProvider.register(host: b, responses: [(200, sse("B"))])
        catalog.updateAt = 1
        catalog.applyEdit = { [weak catalog] in catalog?.pickedProviderID = catalog?.backup.providerID ?? "" }
        let request = TurnRequest(messages: [], model: catalog.primary.model)
        _ = try await collect(routeTransport(catalog).stream(request))
        #expect(catalog.pickedProviderID == catalog.backup.providerID)
        let (idA, idB) = (catalog.primary.providerID, catalog.backup.providerID)
        let limitA = try #require(catalog.reports.first(where: { $0.providerID == idA }))
        let okB = try #require(catalog.reports.first(where: { $0.providerID == idB }))
        #expect(okB.state == .ok)
        #expect(limitA.dispatchedAt <= okB.dispatchedAt)
        // The answer of A arrives after the success of B.
        let late = ProviderHealthStore()
        late.record(okB)
        late.record(limitA)
        #expect(ProviderHealthLogic.level(for: late.state(for: catalog.primary.providerID)) == .warning)
        #expect(late.state(for: catalog.backup.providerID) == .ok)
        _ = try await collect(routeTransport(catalog).stream(request))
        let okA = try #require(catalog.reports.last)
        #expect(okA.providerID == catalog.primary.providerID)
        #expect(okA.state == .ok)
        late.record(okA)
        late.record(limitA) // a replayed old answer cannot bring the warning back
        #expect(late.state(for: catalog.primary.providerID) == .ok)
        #expect(late.state(for: catalog.backup.providerID) == .ok)
    }

    @MainActor
    @Test("Remove/disable/move or Stop between preflight and first SSE POST: do not send or rotate",
          arguments: RouteEdit.allCases)
    private func rejectBeforeFirstPost(_ edit: RouteEdit) async throws {
        let catalog = dispatchFixture()
        let replacement = host()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        for host in [a, b, replacement] {
            FakeProvider.register(host: host, responses: [(200, sse("not expected"))])
        }
        catalog.updateAt = 2 // after quota/readiness, immediately before URLSession.bytes
        catalog.applyEdit = { [weak catalog] in
            guard let catalog else { return }
            switch edit {
            case .removed: catalog.records.removeFirst()
            case .disabled: catalog.records[0].isEnabled = false
            case .newAddress: catalog.records[0].baseURL = "http://\(replacement)/v1"
            case .stop: withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        let cooldowns = ModelCooldownStore()
        let transport = routeTransport(catalog, cooldowns: cooldowns)
        let request = TurnRequest(messages: [], model: catalog.primary.model)
        var events: [TransportEvent] = []
        do {
            for try await event in try await transport.stream(request) { events.append(event) }
            Issue.record("Expected a rejected physical Direct dispatch.")
        } catch {
            #expect(edit == .stop ? error is CancellationError : error is DirectRouteInvalidated)
        }
        #expect(!events.contains(.requestStarted))
        #expect(catalog.health.states.isEmpty)
        #expect(catalog.checks == 2)
        #expect([a, b, replacement].allSatisfy { FakeProvider.count(host: $0) == 0 })
        #expect(cooldowns.availability(for: catalog.primary.key, now: Date()) == .working)
    }

    @MainActor
    @Test("Direct guards every physical request, including SSE correction and completion fallback",
          arguments: [400, 501])
    func rejectsAfterFirstPost(_ status: Int) async throws {
        let catalog = dispatchFixture()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        FakeProvider.register(host: a, responses: [(status, Data("stream not supported".utf8)), (200, sse("wrong"))])
        FakeProvider.register(host: b, responses: [(200, sse("wrong"))])
        // 400 with native tools first corrects and retries SSE (check #3).
        // 501 switches to completion (check #3 = its preflight, #4 = its POST).
        catalog.updateAt = status == 400 ? 3 : 4
        catalog.applyEdit = { [weak catalog] in catalog?.records.removeFirst() }
        let transport = routeTransport(catalog)
        let tools = status == 400
            ? [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])] : nil
        let request = TurnRequest(messages: [], model: catalog.primary.model, tools: tools)
        var events: [TransportEvent] = []
        do {
            for try await event in try await transport.stream(request) { events.append(event) }
            Issue.record("Expected a rejected second physical Direct dispatch.")
        } catch {
            #expect(error is DirectRouteInvalidated)
        }
        #expect(events.filter { $0 == .requestStarted }.count == 1)
        #expect(catalog.checks == catalog.updateAt)
        #expect(catalog.health.states.isEmpty)
        #expect(FakeProvider.count(host: a) == 1)
        #expect(FakeProvider.count(host: b) == 0)
    }

    @MainActor
    @Test("Only actual correction or completion POSTs publish dispatch starts", arguments: [400, 501])
    func dispatchedRetryStartsImmediatelyBeforeItsOwnRequest(_ status: Int) async throws {
        let catalog = dispatchFixture()
        let a = try #require(URL(string: catalog.primary.baseURL)?.host)
        let b = try #require(URL(string: catalog.backup.baseURL)?.host)
        let completion = Data(#"{"choices":[{"message":{"content":"accepted"},"finish_reason":"stop"}]}"#.utf8)
        let success = status == 400 ? sse("accepted") : completion
        FakeProvider.register(host: a, responses: [(status, Data("unsupported".utf8)), (200, success)])
        FakeProvider.register(host: b, responses: [(200, sse("wrong"))])
        let tools = status == 400
            ? [ToolSchema(name: "read_file", description: "", parameters: ["type": "object"])] : nil
        let request = TurnRequest(messages: [], model: catalog.primary.model, tools: tools)
        let events = try await collect(routeTransport(catalog).stream(request))
        #expect(FakeProvider.count(host: a) == 2)
        #expect(FakeProvider.count(host: b) == 0)
        #expect(catalog.checks == (status == 400 ? 3 : 4))
        #expect(catalog.health.state(for: catalog.primary.providerID) == .ok)
        let startIndices = events.indices.filter { events[$0] == .requestStarted }
        let lastStart = try #require(startIndices.last)
        let result = try #require(events.firstIndex(of: .text("accepted")))
        #expect(startIndices.count == 2)
        #expect(lastStart < result)
    }

    @MainActor
    @Test("Route matching uses provider identity and the exact effective endpoint")
    func validatesEndpointNotDisplayName() throws {
        let catalog = dispatchFixture()
        let primary = catalog.primary
        // Equivalent base spellings produce exactly the same completion URL.
        catalog.records[0].baseURL += "/"
        try catalog.authorize(primary)
        // Same host, same model, different account is not a replacement for A.
        catalog.records[1].baseURL = catalog.records[0].baseURL
        catalog.records.removeFirst()
        #expect(throws: DirectRouteInvalidated.self) { try catalog.authorize(primary) }
    }
}
