import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("TurnEngine keeps approved peer reads concurrent")
struct TurnEngineParallelBatchTests {
    private actor Transport: ChatTransport {
        private(set) var admittedResults: [DirectChatMessage] = []
        private var requests = 0

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests += 1
            let isFirst = requests == 1
            if !isFirst { admittedResults = request.messages.filter { $0.role == "tool" } }
            return AsyncThrowingStream { stream in
                if isFirst {
                    stream.yield(.toolCall(NativeToolCall(id: "alpha", name: "read_file", arguments: #"{"path":"A"}"#)))
                    stream.yield(.toolCall(NativeToolCall(id: "beta", name: "read_file", arguments: #"{"path":"B"}"#)))
                    stream.yield(.toolCall(NativeToolCall(id: "denied", name: "write_file", arguments: #"{"path":"C"}"#)))
                    stream.yield(.finish(reason: "tool_calls"))
                } else {
                    stream.yield(.text("finished fixture"))
                    stream.yield(.finish(reason: "stop"))
                }
                stream.finish()
            }
        }
    }

    private struct Approval: TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            tool == "read_file" ? .allow : .deny(reason: "fixture denied")
        }
    }

    private actor Executor: TurnToolExecuting {
        private let holds: [String: AsyncStream<Void>]
        private let trace: AsyncStream<String>.Continuation
        private(set) var admittedPaths: [String] = []

        init(holds: [String: AsyncStream<Void>], trace: AsyncStream<String>.Continuation) {
            self.holds = holds
            self.trace = trace
        }

        func canRunInParallel(_ call: WebToolCall) async -> Bool { true }

        func execute(_ call: WebToolCall) async -> String {
            let path = call.arguments["path"] ?? "unexpected"
            admittedPaths.append(path)
            trace.yield(path)
            if let hold = holds[path] {
                var iterator = hold.makeAsyncIterator()
                _ = await iterator.next()
            }
            return "fixture \(path)"
        }
    }

    @Test("The second approved read starts while the first is held, without admitting a denied write")
    func peerReadsOverlapAndResultsStayOrdered() async throws {
        let (starts, startSink) = AsyncStream<String>.makeStream()
        let (holdA, releaseA) = AsyncStream<Void>.makeStream()
        let (holdB, releaseB) = AsyncStream<Void>.makeStream()
        let transport = Transport()
        let executor = Executor(holds: ["A": holdA, "B": holdB], trace: startSink)
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Approval())

        let run = Task {
            defer { startSink.finish() }
            return try await engine.run(TurnRequest(messages: [], model: "fixture")) { _ in }
        }
        // Timeout only releases a broken fixture; it is never success evidence.
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            startSink.finish()
            releaseA.finish()
            releaseB.finish()
        }
        defer { watchdog.cancel() }

        var iterator = starts.makeAsyncIterator()
        let first = await iterator.next()
        let second = await iterator.next()
        releaseB.finish()
        releaseA.finish()
        #expect(Set([first, second].compactMap { $0 }) == Set(["A", "B"]))
        #expect(try await run.value == .finalAnswer)
        #expect(Set(await executor.admittedPaths) == Set(["A", "B"]))
        let results = await transport.admittedResults
        #expect(results.map(\.toolCallID) == ["alpha", "beta", "denied"])
        #expect(results.map(\.content) == ["fixture A", "fixture B", "fixture denied"])
    }
}
