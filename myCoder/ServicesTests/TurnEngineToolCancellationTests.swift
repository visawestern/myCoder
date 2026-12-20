import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("TurnEngine cooperative cancellation around native tool execution")
struct TurnEngineToolCancellationTests {
    enum Stop: String, CaseIterable, Sendable {
        case approval, announced, inFlight
    }

    private enum TransportFailure: Error, Equatable {
        case fixture
    }

    private final class Transport: ChatTransport, Sendable {
        private let count = Mutex(0)
        private let fails: Bool

        init(fails: Bool = false) { self.fails = fails }

        var requestCount: Int { count.withLock { $0 } }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            let index = count.withLock { value in
                value += 1
                return value
            }
            if fails { throw TransportFailure.fixture }
            return AsyncThrowingStream { continuation in
                if index == 1 {
                    continuation.yield(.toolCall(NativeToolCall(id: "fixture", name: "read_file", arguments: "{}")))
                    continuation.yield(.finish(reason: "tool_calls"))
                } else {
                    continuation.yield(.text("fixture done"))
                    continuation.yield(.finish(reason: "stop"))
                }
                continuation.finish()
            }
        }
    }

    private struct Approval: TurnApprovalGate {
        let stop: Stop?

        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            if stop == .approval { withUnsafeCurrentTask { $0?.cancel() } }
            return .allow
        }
    }

    private actor Executor: TurnToolExecuting {
        let parallel: Bool
        let hold: Bool
        private(set) var calls = 0
        private var started: CheckedContinuation<Bool, Never>?
        private var turnEnded = false
        private var release: CheckedContinuation<Void, Never>?

        init(parallel: Bool, hold: Bool) {
            self.parallel = parallel
            self.hold = hold
        }

        func canRunInParallel(_ call: WebToolCall) async -> Bool { parallel }

        func execute(_ call: WebToolCall) async -> String {
            calls += 1
            if hold {
                // Deliberately non-cooperative: the fake returns a late value
                // after the caller cancels, without running a real tool.
                await withCheckedContinuation { continuation in
                    release = continuation
                    started?.resume(returning: true)
                    started = nil
                }
            }
            return "fixture tool value"
        }

        func waitUntilRunning() async -> Bool {
            if release != nil { return true }
            if turnEnded { return false }
            return await withCheckedContinuation { started = $0 }
        }

        func markTurnEnded() {
            turnEnded = true
            started?.resume(returning: false)
            started = nil
        }

        func finish() {
            release?.resume()
            release = nil
        }
    }

    private actor Events {
        private(set) var values: [TurnEvent] = []
        private let stop: Stop?

        init(stop: Stop? = nil) { self.stop = stop }

        func record(_ event: TurnEvent) {
            values.append(event)
            if case .toolStarted = event, stop == .announced {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
    }

    @Test("Stop prevents new work and suppresses late native tool results",
          arguments: Stop.allCases, [false, true])
    func stopSuppressesToolExecutionAndPublication(stop: Stop, parallel: Bool) async {
        let transport = Transport()
        let executor = Executor(parallel: parallel, hold: stop == .inFlight)
        let events = Events(stop: stop)
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Approval(stop: stop))

        let task = Task {
            do {
                try await engine.run(TurnRequest(messages: [], model: "synthetic")) { await events.record($0) }
            } catch {
                await executor.markTurnEnded()
                throw error
            }
            await executor.markTurnEnded()
        }
        if stop == .inFlight {
            let entered = await executor.waitUntilRunning()
            #expect(entered)
            if entered {
                task.cancel()
                await executor.finish()
            }
        }

        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await executor.calls == (stop == .inFlight ? 1 : 0))
        #expect(transport.requestCount == 1)
        let seen = await events.values
        #expect(!seen.contains { if case .toolFinished = $0 { return true }; return false })
        #expect(!seen.contains { if case .finished = $0 { return true }; return false })
    }

    @Test("An approved fixture tool still completes normally", arguments: [false, true])
    func allowedToolCompletes(parallel: Bool) async throws {
        let transport = Transport()
        let executor = Executor(parallel: parallel, hold: false)
        let engine = TurnEngine(transport: transport, executor: executor, approvals: Approval(stop: nil))
        let events = Events()

        try await engine.run(TurnRequest(messages: [], model: "synthetic")) { await events.record($0) }

        #expect(await executor.calls == 1)
        #expect(transport.requestCount == 2)
        let seen = await events.values
        #expect(seen.contains(.toolFinished(tool: "read_file", callID: "fixture", result: "fixture tool value")))
        #expect(seen.last == .finished(finishReason: "stop"))
    }

    @Test("An unrelated transport failure still propagates unchanged")
    func existingTransportErrorPropagates() async {
        let executor = Executor(parallel: false, hold: false)
        let engine = TurnEngine(transport: Transport(fails: true), executor: executor, approvals: Approval(stop: nil))

        await #expect(throws: TransportFailure.fixture) {
            try await engine.run(TurnRequest(messages: [], model: "synthetic")) { _ in }
        }
        #expect(await executor.calls == 0)
    }
}
