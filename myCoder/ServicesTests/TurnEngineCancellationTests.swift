import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("2.2 · Остановка хода на границах исполнения")
struct TurnEngineCancellationTests {
    enum StopPoint: CaseIterable, Sendable {
        case stream, approval, write, parallelRead, writeLog
    }

    /// Остановка приходит из другой задачи. Исполнитель может успеть записать
    /// файл и вернуть настоящий результат уже после нажатия «Стоп».
    private actor Scenario: ChatTransport, TurnApprovalGate, TurnToolExecuting {
        let point: StopPoint
        let ready: AsyncStream<Void>.Continuation
        var release: CheckedContinuation<Void, Never>?
        var requests = 0
        var approvals: [String] = []
        var executed: [String] = []
        var events: [TurnEvent] = []

        init(_ point: StopPoint, ready: AsyncStream<Void>.Continuation) {
            self.point = point
            self.ready = ready
        }

        func pause() async {
            await withCheckedContinuation { continuation in
                release = continuation
                ready.yield(())
            }
        }

        func resume() {
            release?.resume()
            release = nil
        }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests += 1
            let first = point == .parallelRead ? "read_file" : "write_file"
            let arguments = point == .writeLog ? #"{"path":"a","content":"A"}"# : #"{"path":"a"}"#
            let textOnly = point == .stream || requests > 1
            return AsyncThrowingStream { output in
                if textOnly {
                    output.yield(.text("ответ"))
                    output.yield(.finish(reason: "stop"))
                } else {
                    output.yield(.toolCall(NativeToolCall(
                        id: "1", name: first, arguments: arguments)))
                    output.yield(.toolCall(NativeToolCall(
                        id: "2", name: "write_file", arguments: #"{"path":"b"}"#)))
                    output.yield(.finish(reason: "tool_calls"))
                }
                output.finish()
            }
        }

        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            approvals.append(arguments["path"] ?? "?")
            if point == .approval && approvals.count == 1 { await pause() }
            return .allow
        }

        func canRunInParallel(_ call: WebToolCall) async -> Bool { call.name == "read_file" }

        func execute(_ call: WebToolCall) async -> String {
            executed.append(call.arguments["path"] ?? "?")
            if (point == .write || point == .parallelRead) && executed.count == 1 { await pause() }
            return point == .writeLog ? "ok: wrote a" : "done"
        }

        func observe(_ event: TurnEvent) async {
            switch event {
            case .text where point == .stream: await pause()
            case .console("write_file bytes=1") where point == .writeLog: await pause()
            case .toolStarted, .toolFinished, .finished: events.append(event)
            default: break
            }
        }
    }

    @Test("Стоп сохраняет результат начатого вызова и пропускает очередь", arguments: StopPoint.allCases)
    func stop(_ point: StopPoint) async throws {
        let (signals, ready) = AsyncStream<Void>.makeStream()
        let scenario = Scenario(point, ready: ready)
        let engine = TurnEngine(transport: scenario, executor: scenario, approvals: scenario)
        let task = Task {
            defer { ready.finish() }
            try await engine.run(TurnRequest(messages: [], model: "m")) { await scenario.observe($0) }
        }
        var iterator = signals.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        task.cancel()
        await scenario.resume()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await scenario.requests == 1)
        switch point {
        case .stream, .approval:
            #expect(await scenario.approvals == (point == .stream ? [] : ["a"]))
            #expect(await scenario.executed.isEmpty)
            #expect(await scenario.events.isEmpty)
        case .write, .parallelRead, .writeLog:
            let tool = point == .parallelRead ? "read_file" : "write_file"
            #expect(await scenario.executed == ["a"])
            let arguments = point == .writeLog ? ["path": "a", "content": "A"] : ["path": "a"]
            var expected: [TurnEvent] = [.toolStarted(tool: tool, arguments: arguments, callID: "1")]
            if point == .write { expected.append(.toolFinished(tool: tool, callID: "1", result: "done")) }
            if point == .writeLog { expected.append(.toolFinished(tool: tool, callID: "1", result: "ok: wrote a")) }
            #expect(await scenario.events == expected)
        }
    }
}
