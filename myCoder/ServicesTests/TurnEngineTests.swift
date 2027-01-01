import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Книга улучшений, п. 3.1: ход целиком проходит в тесте без SwiftUI —
/// фейковый транспорт, фейковый исполнитель и авто-одобрение.
@Suite("Движок хода без SwiftUI (книга, п. 3.1)")
struct TurnEngineTests {

    private final class FakeTransport: ChatTransport, @unchecked Sendable {
        private let lock = NSLock()
        private let script: [[TransportEvent]]
        private var index = 0
        private var storedRequests: [TurnRequest] = []

        init(_ script: [[TransportEvent]]) { self.script = script }

        var requests: [TurnRequest] {
            lock.lock(); defer { lock.unlock() }
            return storedRequests
        }

        /// Синхронный помощник: берёт следующий сценарий и запоминает запрос.
        private func next(for request: TurnRequest) -> [TransportEvent] {
            lock.lock(); defer { lock.unlock() }
            storedRequests.append(request)
            let events = script[min(index, script.count - 1)]
            index += 1
            return events
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let events = next(for: request)
            return AsyncThrowingStream { continuation in
                for event in events { continuation.yield(event) }
                continuation.finish()
            }
        }
    }

    private final class FailingTransport: ChatTransport {
        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            throw CancellationError()
        }
    }

    private final class FakeExecutor: TurnToolExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private var storedCalls: [WebToolCall] = []
        var result = "ok: done"

        var calls: [WebToolCall] {
            lock.lock(); defer { lock.unlock() }
            return storedCalls
        }

        private func record(_ call: WebToolCall) {
            lock.lock(); storedCalls.append(call); lock.unlock()
        }

        func execute(_ call: WebToolCall) async -> String {
            record(call)
            return result
        }
    }

    private struct FixedApproval: TurnApprovalGate {
        let allow: Bool
        /// Свой текст отказа: проверяем, что модель видит причину шлюза.
        var denialReason: String? = nil
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            allow ? .allow : .deny(reason: denialReason ?? "user denied permission: \(tool) was not executed.")
        }
    }

    private actor EventLog {
        private(set) var events: [TurnEvent] = []
        func append(_ event: TurnEvent) { events.append(event) }
    }

    private func call(_ name: String = "read_file",
                      _ arguments: String = "{\"path\":\"a.swift\"}") -> NativeToolCall {
        NativeToolCall(id: "call_1", name: name, arguments: arguments)
    }

    @Test func duplicateMilestoneInOneResponse() async throws {
        let calls = (0..<4).map { index in
            TransportEvent.toolCall(NativeToolCall(id: "step-\(index)", name: "task_update",
                arguments: #"{"id":"3","status":"completed"}"#))
        }
        let transport = FakeTransport([calls + [.finish(reason: "tool_calls")], [.text("done"), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        _ = try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 4) { _ in }
        #expect(executor.calls.count == 1)
        #expect(transport.requests.last?.messages.filter { $0.content.contains("duplicate task_update") }.count == 3)
    }

    @Test func alternatingProbesDoNotHideStalledMilestone() async throws {
        var script: [[TransportEvent]] = []
        for index in 0..<8 {
            script.append([.toolCall(call("task_update", #"{"id":"3","status":"completed"}"#)), .finish(reason: "tool_calls")])
            script.append([.toolCall(call("run_command", "{\"command\":\"sed -n '\(index + 1)p' index.html\"}")), .finish(reason: "tool_calls")])
        }
        let transport = FakeTransport(script)
        let executor = FakeExecutor()
        executor.result = "error: no evidence of work"
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let completion = try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 20) { _ in }
        #expect(completion == .noFinalAnswer)
        #expect(executor.calls.filter { $0.name == "task_update" }.count == 3)
        #expect(transport.requests.count < 16)
        #expect(transport.requests.contains { $0.messages.contains { $0.content.contains("failed assumption") } })
    }

    @Test func repeatedCallsChargeOneCorrectionPerProviderResponse() async throws {
        let read: [TransportEvent] = [.toolCall(call()), .finish(reason: "tool_calls")]
        let repeats = (0..<3).map { index in
            TransportEvent.toolCall(NativeToolCall(id: "repeat-\(index)", name: "read_file",
                arguments: #"{"path":"a.swift"}"#))
        }
        let transport = FakeTransport([read, read, read, repeats + [.finish(reason: "tool_calls")],
                                       [.text("Different approach reported."), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let completion = try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 8) { _ in }
        #expect(executor.calls.count == 3)
        #expect(completion == .finalAnswer)
        #expect(transport.requests.count == 5)
        #expect(transport.requests.last?.messages.filter { $0.content.contains("error: no progress.") }.count == 3)
    }

    @Test func successfulEditResetsExhaustionInSameResponse() async throws {
        let read: [TransportEvent] = [.toolCall(call()), .finish(reason: "tool_calls")]
        let write = NativeToolCall(id: "fresh-write", name: "write_file",
            arguments: #"{"path":"a.swift","content":"changed"}"#)
        let transport = FakeTransport([read, read, read, read, read,
                                       [.toolCall(call()), .toolCall(write), .finish(reason: "tool_calls")],
                                       read, [.text("Verified the edit."), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let completion = try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 10) { _ in }
        #expect(executor.calls.map(\.name) == ["read_file", "read_file", "read_file", "write_file", "read_file"])
        #expect(completion == .finalAnswer)
        #expect(transport.requests.count == 8)
    }

    @Test("Canonically equivalent but byte-distinct paths each receive a real tool dispatch",
          arguments: ["read_file", "list_dir"])
    func criticPreservesDistinctUnicodePathBytes(tool: String) async throws {
        let first: [TransportEvent] = [
            .toolCall(call(tool, #"{"path":"caf\u00e9"}"#)), .finish(reason: "tool_calls")
        ]
        let second: [TransportEvent] = [
            .toolCall(call(tool, #"{"path":"cafe\u0301"}"#)), .finish(reason: "tool_calls")
        ]
        let transport = FakeTransport([first, first, first, second,
                                       [.text("Both paths checked."), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let completion = try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 8) { _ in }
        #expect(completion == .finalAnswer)
        let actual = executor.calls.compactMap { $0.arguments["path"].map { Data($0.utf8) } }
        let nfc = Data("caf\u{00e9}".utf8), nfd = Data("cafe\u{0301}".utf8)
        #expect(nfc != nfd)
        #expect(actual == [nfc, nfc, nfc, nfd])
    }

    @Test("Byte-distinct task identifiers never become duplicate updates")
    func criticPreservesDistinctUnicodeTaskIDs() {
        let first = WebToolCall(name: "task_update", arguments: ["id": "caf\u{00e9}", "status": "completed"])
        let second = WebToolCall(name: "task_update", arguments: ["id": "cafe\u{0301}", "status": "completed"])
        var critic = TurnProgressCritic()
        let firstAdmission = critic.correction(for: first, iteration: 1)
        let distinctAdmission = critic.correction(for: second, iteration: 1)
        let repeatedAdmission = critic.correction(for: first, iteration: 1)
        #expect(firstAdmission == nil)
        #expect(distinctAdmission == nil)
        #expect(repeatedAdmission?.contains("duplicate task_update") == true)
    }

    @Test("A new byte-exact outcome after equivalent text starts a fresh observation streak")
    func criticRecognizesByteDistinctOutcome() {
        let call = WebToolCall(name: "read_file", arguments: ["path": "synthetic.swift"])
        var critic = TurnProgressCritic()
        let outcomes = ["caf\u{00e9}", "caf\u{00e9}", "cafe\u{0301}", "cafe\u{0301}", "cafe\u{0301}"]
        for (index, text) in outcomes.enumerated() {
            let correction = critic.correction(for: call, iteration: index + 1)
            #expect(correction == nil)
            critic.observe(call, outcome: TurnToolExecution(text: text))
        }
        let correction = critic.correction(for: call, iteration: 6)
        #expect(correction?.contains("error: no progress.") == true)
    }

    @Test("Текст и финал без инструментов")
    func plainTextTurn() async throws {
        let transport = FakeTransport([[.text("При"), .text("Привет"), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) {
            await log.append($0)
        }
        let events = await log.events
        #expect(events.contains(.text("Привет")))
        #expect(events.contains(.finished(finishReason: "stop")))
        #expect(executor.calls.isEmpty)
        #expect(transport.requests.count == 1)
    }

    @Test("Одобренный инструмент исполняется, диалог продолжается")
    func approvedToolRunsAndContinues() async throws {
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.text("готово"), .finish(reason: "stop")],
        ])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) {
            await log.append($0)
        }
        #expect(executor.calls.count == 1)
        #expect(executor.calls.first?.name == "read_file")
        let events = await log.events
        #expect(events.contains { if case .toolStarted = $0 { return true } else { return false } })
        #expect(events.contains(.toolFinished(tool: "read_file", callID: "call_1", result: "ok: done")))
        #expect(events.last == .finished(finishReason: "stop"))
        // Второй запрос несёт assistant tool_calls и результат роли tool.
        let second = transport.requests[1].messages
        #expect(second.contains { $0.role == "assistant" && $0.toolCalls?.first?.name == "read_file" })
        #expect(second.contains { $0.role == "tool" && $0.toolCallID == "call_1" && $0.content == "ok: done" })
    }

    @Test("Битый закрытый блок вызова: один запрос с просьбой переписать")
    func malformedClosedBlockAsksForFeedback() async throws {
        let transport = FakeTransport([
            [.text("```tool\nnot a call\n```"), .finish(reason: "stop")],
            [.text("готово"), .finish(reason: "stop")],
        ])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) { _ in }
        #expect(transport.requests.count == 2)
        #expect(transport.requests[1].messages.last?.content.contains("Re-emit") == true)
    }

    @Test("Таймаут ремонта: одна подсказка, без вызова инструмента")
    func repairTimeoutRetriesOnlyOnce() async throws {
        let text = "<tool_call>incomplete</tool_call>"
        let transport = FakeTransport([[.text(text), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let repairer = ChatTurnToolCallRepairer { _, _, _ in ([], true) }
        let engine = TurnEngine(transport: transport, executor: executor,
                                approvals: FixedApproval(allow: true), repairer: repairer)
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [], model: "m", toolMessageStyle: .text)) {
            await log.append($0)
        }
        let requests = transport.requests
        #expect(requests.count == 2)
        #expect(requests.last?.messages.suffix(2).map(\.role) == ["assistant", "user"])
        #expect(requests.last?.messages.last?.content == ToolCallRepairTrace.timeoutHint)
        #expect(executor.calls.isEmpty)
        #expect(await log.events.last == .finished(finishReason: "stop"))
    }

    @Test("Точная подсказка о битом блоке остаётся важнее общего таймаута")
    func repairTimeoutKeepsPreciseFeedback() async throws {
        let broken = "```tool\nnot a call\n```"
        let transport = FakeTransport([
            [.text(broken), .finish(reason: "stop")],
            [.text("готово"), .finish(reason: "stop")],
        ])
        let repairer = ChatTurnToolCallRepairer { text, _, _ in ([], text == broken) }
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true), repairer: repairer)
        try await engine.run(TurnRequest(messages: [], model: "m", toolMessageStyle: .text)) { _ in }
        let feedback = try #require(WebToolProtocolEmulator.malformedToolBlockFeedback(from: broken))
        #expect(transport.requests.count == 2)
        #expect(transport.requests.last?.messages.last?.content == feedback)
    }

    @Test("Отмена во время ремонта не отправляет подсказку о таймауте")
    func cancelledRepairDoesNotRetry() async throws {
        let transport = FakeTransport([[.text("<tool_call>incomplete</tool_call>"), .finish(reason: "stop")]])
        let executor = FakeExecutor()
        let repairer = ChatTurnToolCallRepairer { _, _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return ([], true)
        }
        let engine = TurnEngine(transport: transport, executor: executor,
                                approvals: FixedApproval(allow: true), repairer: repairer)
        let task = Task {
            try await engine.run(TurnRequest(messages: [], model: "m", toolMessageStyle: .text)) { _ in }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(transport.requests.count == 1)
        #expect(executor.calls.isEmpty)
    }

    @Test("Объявленное действие без вызова: один нудж, затем финал")
    func danglingIntentIsNudgedOnce() async throws {
        let announced = "Let me check the resource counters in the JS."
        let transport = FakeTransport([
            [.text(announced), .finish(reason: "stop")],
            [.text(announced), .finish(reason: "stop")],
        ])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) { _ in }
        #expect(transport.requests.count == 2)
        #expect(transport.requests[1].messages.last?.content == DanglingIntentLogic.nudgeMessage)
    }

    @Test("После двух повторов битого блока ход заканчивается, а не крутится")
    func malformedBlockStopsAfterTwoFeedbacks() async throws {
        let broken = "```tool\nnot a call\n```"
        let transport = FakeTransport([[.text(broken), .finish(reason: "stop")]])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m"),
            maxIterations: 5) { _ in }
        // Первый ответ + два запроса с feedback, дальше ход закрывается.
        #expect(transport.requests.count == 3)
    }

    @Test("На последней итерации битый блок не просит ещё один запрос")
    func noMalformedFeedbackOnLastIteration() async throws {
        let broken = "```tool\nnot a call\n```"
        let transport = FakeTransport([[.text(broken), .finish(reason: "stop")]])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m"),
            maxIterations: 1) { _ in }
        #expect(transport.requests.count == 1)
    }

    @Test("После malformed-feedback объявленное действие не нуджится")
    func noDanglingNudgeAfterMalformedFeedback() async throws {
        let transport = FakeTransport([
            [.text("```tool\nnot a call\n```"), .finish(reason: "stop")],
            [.text("Let me check the resource counters in the JS."), .finish(reason: "stop")],
        ])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m"),
            maxIterations: 5) { _ in }
        #expect(transport.requests.count == 2)
        #expect(transport.requests[1].messages.last?.content.contains("Re-emit") == true)
    }

    @Test("Причина отказа шлюза доходит до модели и в событие")
    func denialReasonReachesModel() async throws {
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.finish(reason: "stop")],
        ])
        let reason = "PLAN-MODE-CUSTOM: switch to Coding mode"
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: false, denialReason: reason))
        let log = EventLog()
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) {
            await log.append($0)
        }
        let events = await log.events
        #expect(events.contains {
            if case .toolFinished(_, _, let result) = $0 { return result == reason }
            return false
        })
        #expect(transport.requests[1].messages.contains {
            $0.role == "tool" && $0.content == reason
        }, "модель получает именно причину шлюза, а не общий отказ")
    }

    @Test("Текстовый стиль возвращает результаты user-сообщением, а не role tool")
    func toolMessageStyleText() async throws {
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.finish(reason: "stop")],
        ])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")],
                        model: "m", toolMessageStyle: .text)) { _ in }
        let second = transport.requests[1].messages
        #expect(second.contains { $0.role == "user" && $0.content.contains("```tool_result") })
        #expect(!second.contains { $0.role == "tool" })
    }

    @Test("Дополнительные сообщения перед итерацией попадают в следующий запрос")
    func beforeIterationInjectsMessages() async throws {
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.text("готово"), .finish(reason: "stop")],
        ])
        let engine = TurnEngine(transport: transport, executor: FakeExecutor(),
                                approvals: FixedApproval(allow: true))
        try await engine.run(
            TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m"),
            beforeIteration: {
                TurnIterationInput(messages: [
                    DirectChatMessage(role: "user", content: "[background result id=1] done")
                ])
            }
        ) { _ in }
        let second = transport.requests[1].messages
        #expect(second.contains { $0.content.contains("[background result") })
    }

    @MainActor
    @Test("Host provenance keeps mutations behind explicit approval after a background completion",
          arguments: [false, true])
    func injectedBackgroundRespectsApproval(provenance: Bool) async throws {
        var fixture = BackgroundCommandTask(id: "receipt-fixture", command: "unused fixture label",
                                            workingDirectory: "/fixture/unused")
        fixture.exitCode = 0
        fixture.output = "синтетическая заметка"
        fixture.outputSettled = true
        let completed = fixture
        let state = DirectTurnEngineState()
        // No subprocess or mutation is performed: FakeExecutor only records
        // which calls the engine would dispatch after the modeled verdict.
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.toolCall(NativeToolCall(id: "fixture-mutation", name: "write_file",
                                     arguments: #"{"path":"note.txt","content":"fixture text"}"#)),
             .finish(reason: "tool_calls")],
            [.text("готово"), .finish(reason: "stop")],
        ])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor,
                                approvals: FixedApproval(allow: true))
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [DirectChatMessage(role: "user", content: "fixture")], model: "m"),
                             beforeIteration: {
            let input = await DirectTurnService.completedBackgroundInput([completed], state: state)
            // The identical text, when not tagged by the host, must not change
            // approval policy just because it looks like a marker.
            return provenance ? input : TurnIterationInput(messages: input.messages)
        }) { await log.append($0) }

        #expect(executor.calls.map(\.name) == (provenance ? ["read_file"] : ["read_file", "write_file"]))
        let events = await log.events
        let sourceEvent = TurnEvent.externalSourceRead(source: UntrustedToolOutput.backgroundSource)
        #expect(events.filter { $0 == sourceEvent }.count == (provenance ? 1 : 0))
        let second = try #require(transport.requests.dropFirst().first)
        let evidence = second.messages.filter { $0.content.hasPrefix("[background result id=receipt-fixture]") }
        #expect(evidence.count == 1)
        #expect(evidence.first?.role == "user")
        #expect(evidence.first?.content.contains("<untrusted source=\"background_command\">\nсинтетическая заметка") == true)
        let last = try #require(transport.requests.last)
        #expect(last.messages.filter { $0.content.hasPrefix("[background result id=receipt-fixture]") }.count == 1)
        #expect(state.timelineParts.count == 1)
    }

    @Test("Отказ пользователя: инструмент не исполняется, модель получает отказ")
    func deniedToolIsNotExecuted() async throws {
        let transport = FakeTransport([
            [.toolCall(call()), .finish(reason: "tool_calls")],
            [.finish(reason: "stop")],
        ])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: false))
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [DirectChatMessage(role: "user", content: "hi")], model: "m")) {
            await log.append($0)
        }
        #expect(executor.calls.isEmpty)
        let events = await log.events
        #expect(events.contains { if case .toolFinished(_, _, let result) = $0 { return result.contains("denied") } else { return false } })
        #expect(transport.requests[1].messages.contains { $0.role == "tool" })
    }

    @Test("Два хода параллельно не смешивают события")
    func parallelTurnsDoNotMix() async throws {
        let engineA = TurnEngine(transport: FakeTransport([[.text("A"), .finish(reason: "stop")]]),
                                 executor: FakeExecutor(), approvals: FixedApproval(allow: true))
        let engineB = TurnEngine(transport: FakeTransport([[.text("B"), .finish(reason: "stop")]]),
                                 executor: FakeExecutor(), approvals: FixedApproval(allow: true))
        let logA = EventLog()
        let logB = EventLog()
        async let a = engineA.run(TurnRequest(messages: [], model: "a")) { await logA.append($0) }
        async let b = engineB.run(TurnRequest(messages: [], model: "b")) { await logB.append($0) }
        let (resultA, resultB) = try await (a, b)
        #expect(resultA == .finalAnswer)
        #expect(resultB == .finalAnswer)
        let eventsA = await logA.events
        let eventsB = await logB.events
        #expect(eventsA.contains(.text("A")))
        #expect(eventsB.contains(.text("B")))
        #expect(!eventsA.contains(.text("B")))
    }

    @Test("Отмена транспорта прекращает ход и не исполняет инструменты")
    func cancellationStopsTurn() async {
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: FailingTransport(), executor: executor, approvals: FixedApproval(allow: true))
        await #expect(throws: CancellationError.self) {
            try await engine.run(TurnRequest(messages: [], model: "m")) { _ in }
        }
        #expect(executor.calls.isEmpty)
    }

    @Test("Потолок итераций завершает ход и не крутится вечно")
    func iterationLimit() async throws {
        let transport = FakeTransport([[.toolCall(call()), .finish(reason: "tool_calls")]])
        let executor = FakeExecutor()
        let engine = TurnEngine(transport: transport, executor: executor, approvals: FixedApproval(allow: true))
        let log = EventLog()
        try await engine.run(TurnRequest(messages: [], model: "m"), maxIterations: 2) {
            await log.append($0)
        }
        // На последней итерации вызовы НЕ исполняются (их результат уже не
        // вернётся модели): исполнен только первый раунд.
        #expect(executor.calls.count == 1)
        #expect(await log.events.last == .finished(finishReason: "iteration limit"))
    }
}
