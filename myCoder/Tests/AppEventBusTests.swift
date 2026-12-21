import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
import MyCoderTestSupport

/// Событийная шина приложения: порядок seq, пробуждение long-poll,
/// кольцевой буфер, хуки центра разрешений.
@Suite("AppEventBus — события через API")
struct AppEventBusTests {

    @Test("publish присваивает растущие seq, чтение отдаёт всё после since")
    func sequenceAndRead() async {
        let bus = AppEventBus()
        bus.publish("one", payload: ["n": 1])
        bus.publish("two", payload: ["n": 2])
        let events = await bus.events(after: 0, waitTimeout: 0)
        #expect(events.map(\.type) == ["one", "two"])
        #expect(events.map(\.seq) == [1, 2])
        let afterFirst = await bus.events(after: 1, waitTimeout: 0)
        #expect(afterFirst.map(\.type) == ["two"])
    }

    @Test("long-poll просыпается при новом событии")
    func waiterWakesOnPublish() async {
        let bus = AppEventBus()
        let seq = bus.lastSeq
        let waiting = Task { await bus.events(after: seq, waitTimeout: 5) }
        // Даём waiter'у встать на ожидание, затем публикуем.
        try? await Task.sleep(nanoseconds: 100_000_000)
        bus.publish("wake", payload: [:])
        let events = await waiting.value
        #expect(events.map(\.type) == ["wake"])
    }

    @Test("таймаут ожидания без событий возвращает пустой список")
    func waiterTimesOutEmpty() async {
        let bus = AppEventBus()
        let events = await bus.events(after: 0, waitTimeout: 0.05)
        #expect(events.isEmpty)
    }

    @Test("кольцевой буфер ограничен, seq продолжается")
    func ringBufferCapped() async {
        let bus = AppEventBus()
        for i in 0..<1100 { bus.publish("bulk", payload: ["i": i]) }
        let events = await bus.events(after: 0, waitTimeout: 0)
        #expect(events.count <= 1000)
        #expect(events.last?.seq == 1100)
    }
}

@MainActor
@Suite("GET /api/events — событийный канал")
struct AppEventBusRouteTests {
    @Test("Без состояния окна маршрут возвращает только ошибку готовности")
    func eventsRouteNotReady() async throws {
        let server = makeServer()
        server.appStateProvider = { nil }
        let response = await server.routeRequest(
            method: "GET", path: "/api/events", body: "", query: "since=0&wait=0")
        expectNotReady(try json(response))
    }

    @Test("События, вопрос, разрешения и цель относятся к текущему окну")
    func eventsRouteResponds() async throws {
        let state = try makeState("own")
        defer { removeFixtureHome(state) }
        let server = makeServer()
        server.appStateProvider = { state }
        let since = state.environment.events.lastSeq
        state.environment.events.publish("fixture.notice", payload: ["owner": "own"])

        let response = await server.routeRequest(
            method: "GET", path: "/api/events", body: "", query: "since=\(since)&wait=0")
        let payload = try json(response)
        #expect(payload["error"] == nil)
        let events = try #require(payload["events"] as? [[String: Any]])
        #expect(events.map { $0["type"] as? String } == ["fixture.notice"])
        #expect(payload["nextSeq"] as? Int64 == since + 1)
        let approvals = try #require(payload["pendingApprovals"] as? [[String: Any]])
        #expect(approvals.map { $0["callId"] as? String } == ["call-own"])
        let question = try #require(payload["pendingQuestion"] as? [String: Any])
        #expect(question["requestId"] as? String == "question-own")
        let goal = try #require(payload["activeGoal"] as? [String: Any])
        #expect(goal["title"] as? String == "goal-own")
    }

    @Test("Смена или закрытие окна во время чтения отменяет весь снимок", arguments: [false, true])
    func changingOwnerDiscardsSnapshot(rebound: Bool) async throws {
        let original = try makeState("original")
        defer { removeFixtureHome(original) }
        let replacement = try makeState("replacement")
        defer { removeFixtureHome(replacement) }
        let server = makeServer()
        let capture = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        var current: AppState? = original
        server.appStateProvider = {
            let owner = current
            capture.continuation.yield(())
            return owner
        }
        let since = original.environment.events.lastSeq
        let pending = Task {
            defer { capture.continuation.finish() }
            return await server.routeRequest(
                method: "GET", path: "/api/events", body: "", query: "since=\(since)&wait=2")
        }
        var initialRead = capture.stream.makeAsyncIterator()
        guard case .some = await initialRead.next() else {
            Issue.record("The route did not capture the first window")
            return
        }
        current = rebound ? replacement : nil
        original.environment.events.publish("fixture.notice", payload: ["owner": "original"])

        let response = await pending.value
        expectNotReady(try json(response))
    }

    private func makeServer() -> MyCoderAPIServer {
        let server = MyCoderAPIServer()
        server.remoteTokenStore = InMemoryRemoteTokenStore()
        return server
    }

    private func makeState(_ label: String) throws -> AppState {
        try #require(TestRunDetector.isRunningTests)
        let state = AppState(defaults: TestDefaults("event-route-\(label)"),
                             databaseBridge: DatabaseBridge(db: .createInMemory()))
        let home = state.registryHomeDirectory
        try #require(home.deletingLastPathComponent().standardizedFileURL.path
            == FileManager.default.temporaryDirectory.standardizedFileURL.path)
        try #require(home.lastPathComponent.hasPrefix("mycoder-test-home-"))
        let session = ChatSession(id: "session-\(label)", directory: ChatSession.standaloneProjectKey)
        state.selectedSession = session
        state.pendingQuestionRequest = PendingQuestionRequest(
            requestID: "question-\(label)", sessionID: session.id, questions: [])
        let approval = PendingToolApproval(callID: "call-\(label)", tool: "fixture", message: "Fixture")
        state.environment.approvals.register(approval, sessionID: session.id, assistantID: "fixture")
        do {
            let goal = UserGoal(title: "goal-\(label)", state: .active, chatID: session.id)
            let unrelated = UserGoal(title: "other-chat-\(label)", state: .active,
                                     updatedAt: goal.updatedAt.addingTimeInterval(1), chatID: "other-chat")
            try GoalStore.save([unrelated, goal], homeDirectory: home)
        } catch {
            removeFixtureHome(state)
            throw error
        }
        return state
    }

    private func removeFixtureHome(_ state: AppState) {
        let home = state.registryHomeDirectory
        guard FileManager.default.fileExists(atPath: home.path) else { return }
        do { try FileManager.default.removeItem(at: home) }
        catch { Issue.record("Could not remove synthetic event fixture home: \(error)") }
    }

    private func json(_ response: String) throws -> [String: Any] {
        #expect(response.hasPrefix("HTTP/1.1 200 OK\r\n"))
        let separator = try #require(response.range(of: "\r\n\r\n"))
        let body = Data(response[separator.upperBound...].utf8)
        return try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    private func expectNotReady(_ payload: [String: Any]) {
        #expect(payload["error"] as? String == "app not ready")
        #expect(Set(payload.keys) == ["error"])
    }
}

@MainActor
@Suite("AppEventBus — хуки разрешений инструментов")
struct AppEventBusApprovalTests {

    @Test("register/resolve публикуют события в шину")
    func approvalHooksPublish() {
        // Своя шина и своя очередь (книга, п. 3.4): параллельные suite'ы
        // больше не пишут в общую шину.
        let bus = AppEventBus()
        let center = ToolApprovalCenter(events: bus)
        let before = bus.lastSeq
        let sessionID = "events-bus-\(UUID().uuidString)"
        let approval = PendingToolApproval(
            callID: "call-1", tool: "write_file", message: "Записать файл?",
            isDestructive: true)
        center.register(approval, sessionID: sessionID, assistantID: "a1")
        center.resolve(id: approval.id, approved: true)

        let events = bus.buffered(after: before)
        let types = events.map(\.type)
        #expect(types.contains("tool.approval.pending"))
        #expect(types.contains("tool.approval.resolved"))
        // Фильтр по id: параллельные suite'ы публикуют в общую шину свои события.
        let pending = events.first {
            $0.type == "tool.approval.pending" && ($0.payload["id"] as? String) == approval.id
        }
        #expect(pending?.payload["tool"] as? String == "write_file")
        #expect(pending?.payload["sessionId"] as? String == sessionID)
        #expect(pending?.payload["isDestructive"] as? Bool == true)
        let resolved = events.first {
            $0.type == "tool.approval.resolved" && ($0.payload["id"] as? String) == approval.id
        }
        #expect(resolved?.payload["approved"] as? Bool == true)
    }
}
