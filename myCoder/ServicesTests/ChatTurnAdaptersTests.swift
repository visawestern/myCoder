import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 3.1: адаптеры прямого хода живут в Services и
/// проверяются без SwiftUI.
@MainActor
@Suite("Адаптеры прямого хода (книга 3.1)")
struct ChatTurnAdaptersTests {

    private actor Recorder {
        private(set) var values: [(String, Bool)] = []
        func add(_ value: (String, Bool)) { values.append(value) }
    }

    @Test("Отпечаток вызова не зависит от порядка аргументов")
    func fingerprintIsOrderIndependent() {
        let a = WebToolCall(name: "write_file", arguments: ["path": "a", "content": "x"])
        let b = WebToolCall(name: "write_file", arguments: ["content": "x", "path": "a"])
        #expect(DirectTurnEngineState.fingerprint(a) == DirectTurnEngineState.fingerprint(b))
        #expect(DirectTurnEngineState.fingerprint(a) != DirectTurnEngineState.fingerprint(
            WebToolCall(name: "edit_file", arguments: ["path": "a", "content": "x"])))
    }

    @Test("Отпечаток не склеивает разные наборы аргументов (нет коллизии)")
    func fingerprintHasNoCollision() {
        // Склейка "k=v&…" давала одинаковый отпечаток этим двум вызовам, и
        // одобренный вызов снимал бы гейт с другого.
        let first = WebToolCall(name: "write_file", arguments: ["content": "c&path=p"])
        let second = WebToolCall(name: "write_file", arguments: ["content": "c", "path": "p"])
        #expect(DirectTurnEngineState.fingerprint(first) != DirectTurnEngineState.fingerprint(second))
    }

    @Test("Транспорт превращает обновления в события text/reasoning и вызовы")
    func transportEmitsEvents() async throws {
        let update = DirectChatStreamUpdate(content: "Привет", reasoning: "думаю", usage: nil)
        let result = DirectChatResult(
            content: "Привет ```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a\"}}\n```",
            finishReason: "tool_calls")
        let transport = ChatTurnTransport { _, onUpdate in
            onUpdate(update)
            return result
        }
        let stream = try await transport.stream(TurnRequest(
            messages: [DirectChatMessage(role: "user", content: "hi")], model: "m"))
        var events: [TransportEvent] = []
        for try await event in stream { events.append(event) }
        #expect(events.contains(.text("Привет")))
        #expect(events.contains(.reasoning("думаю")))
        #expect(events.contains {
            if case .toolCall(let call) = $0 { return call.name == "read_file" }
            return false
        })
        #expect(events.last == .finish(reason: "tool_calls"))
    }

    @Test("Reasoning отдаётся дельтой при накопительных обновлениях")
    func reasoningIsDelta() async throws {
        let transport = ChatTurnTransport { _, onUpdate in
            onUpdate(DirectChatStreamUpdate(content: "", reasoning: "дум", usage: nil))
            onUpdate(DirectChatStreamUpdate(content: "", reasoning: "думаю", usage: nil))
            return DirectChatResult(content: "", finishReason: "stop")
        }
        let stream = try await transport.stream(TurnRequest(messages: [], model: "m"))
        var reasoning: [String] = []
        for try await event in stream {
            if case .reasoning(let chunk) = event { reasoning.append(chunk) }
        }
        #expect(reasoning == ["дум", "аю"], "вторая порция — только новая часть")
    }

    @Test("Ошибка send пробрасывается в поток")
    func sendErrorPropagates() async throws {
        struct SendError: Error, Equatable {}
        let transport = ChatTurnTransport { _, _ in throw SendError() }
        let stream = try await transport.stream(TurnRequest(messages: [], model: "m"))
        do {
            for try await _ in stream {}
            Issue.record("ожидалась ошибка")
        } catch let error as SendError {
            #expect(error == SendError())
        }
    }

    @Test("Usage финального результата тоже попадает в события")
    func resultUsageIsEmitted() async throws {
        let usage = UsageCapture(promptTokens: 5, completionTokens: 2,
                                 modelID: "m", providerID: "p")
        let transport = ChatTurnTransport { _, _ in
            DirectChatResult(content: "ok", usage: usage, finishReason: "stop")
        }
        let stream = try await transport.stream(TurnRequest(messages: [], model: "m"))
        var usages: [UsageCapture] = []
        for try await event in stream {
            if case .usage(let value) = event { usages.append(value) }
        }
        #expect(usages == [usage])
    }

    @Test("Обрыв по лимиту не отдаёт текстовые вызовы")
    func cutByLimitYieldsNoTextCalls() async throws {
        let result = DirectChatResult(content: "```tool\n{\"name\": \"write_file\"", finishReason: "length")
        let transport = ChatTurnTransport { _, _ in result }
        let stream = try await transport.stream(TurnRequest(messages: [], model: "m"))
        var hasCall = false
        for try await event in stream {
            if case .toolCall = event { hasCall = true }
        }
        #expect(!hasCall)
    }

    @Test("Гейт передаёт признак внешнего чтения в решение")
    func gatePassesAfterExternalRead() async {
        let recorder = Recorder()
        let gate = ChatTurnApprovalGate { call, afterExternalRead in
            await recorder.add((call.name, afterExternalRead))
            return .allow
        }
        _ = await gate.approve(tool: "read_file", arguments: [:])
        _ = await gate.approveAfterExternalRead(tool: "write_file", arguments: [:], source: "web_fetch")
        let values = await recorder.values
        #expect(values.map(\.0) == ["read_file", "write_file"])
        #expect(values.map(\.1) == [false, true])
    }

    @Test("Исполнитель проксирует замыкание")
    func executorProxies() async {
        let executor = ChatTurnToolExecutor { call in "ok: \(call.name)" }
        let result = await executor.execute(WebToolCall(name: "list_dir", arguments: [:]))
        #expect(result == "ok: list_dir")
    }
}
