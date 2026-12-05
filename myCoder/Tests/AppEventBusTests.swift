import Foundation
import Testing
@testable import myCoder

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

@Suite("GET /api/events — событийный канал")
struct AppEventBusRouteTests {

    @Test("routeRequest отдаёт события и pending-снапшот")
    func eventsRouteResponds() async throws {
        let response = await MyCoderAPIServer.shared.routeRequest(
            method: "GET", path: "/api/events", body: "", query: "since=0&wait=0")
        #expect(response.contains("200"))
        #expect(response.contains("\"events\""))
        #expect(response.contains("\"nextSeq\""))
        #expect(response.contains("\"pendingApprovals\""))
        #expect(response.contains("\"pendingQuestion\""))
    }
}

@MainActor
@Suite("AppEventBus — хуки разрешений инструментов")
struct AppEventBusApprovalTests {

    @Test("register/resolve публикуют события в шину")
    func approvalHooksPublish() {
        let center = ToolApprovalCenter.shared
        // НЕ resetForTesting(): центр — общий синглтон, параллельные suite'ы
        // держат свои регистрации; сброс сносил чужие pending (упавший прогон
        // 2026-12-05). Убираем только свою регистрацию через resolve.
        let before = AppEventBus.shared.lastSeq
        let sessionID = "events-bus-\(UUID().uuidString)"
        let approval = PendingToolApproval(
            callID: "call-1", tool: "write_file", message: "Записать файл?",
            isDestructive: true)
        center.register(approval, sessionID: sessionID, assistantID: "a1")
        center.resolve(id: approval.id, approved: true)

        let events = AppEventBus.shared.buffered(after: before)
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
