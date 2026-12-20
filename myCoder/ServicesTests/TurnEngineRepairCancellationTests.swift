import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Stop during Direct text repair closes the repair stage")
struct TurnEngineRepairCancellationTests {
    private final class Fixture: ChatTransport, TurnToolExecuting, TurnApprovalGate, Sendable {
        let elapsed = Mutex(Date(timeIntervalSinceReferenceDate: 1_000))
        let requests = Mutex(0)
        let approvals = Mutex(0)
        let executions = Mutex(0)
        let events = Mutex<[TurnEvent]>([])

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.withLock { $0 += 1 }
            elapsed.withLock { $0 += 2 }
            return AsyncThrowingStream { stream in
                stream.yield(.text("Partial answer"))
                stream.yield(.finish(reason: "stop"))
                stream.finish()
            }
        }

        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            approvals.withLock { $0 += 1 }
            return .allow
        }

        func execute(_ call: WebToolCall) async -> String {
            executions.withLock { $0 += 1 }
            return "fixture result"
        }
    }

    @Test("A late no-call or recovered-call result cannot complete a stopped turn", arguments: [false, true])
    func cancelAfterRepairReturns(recoveredCall: Bool) async {
        let fixture = Fixture()
        let repair = ChatTurnToolCallRepairer { _, _, _ in
            fixture.elapsed.withLock { $0 += 7 }
            withUnsafeCurrentTask { $0?.cancel() }
            let calls = recoveredCall ? [WebToolCall(name: "read_file", arguments: ["path": "fixture.swift"])] : []
            return (calls, false)
        }
        let engine = TurnEngine(transport: fixture, executor: fixture, approvals: fixture,
                                repairer: repair, now: { fixture.elapsed.withLock { $0 } })
        let task = Task {
            try await engine.run(TurnRequest(messages: [], model: "fixture", toolMessageStyle: .text),
                                 maxIterations: 1) { event in
                fixture.events.withLock { $0.append(event) }
            }
        }
        let stopped = switch await task.result {
        case .failure(let error): error is CancellationError
        case .success: false
        }
        #expect(stopped)
        let events = fixture.events.withLock { $0 }
        #expect(fixture.requests.withLock { $0 } == 1)
        #expect(fixture.approvals.withLock { $0 } == 0)
        #expect(fixture.executions.withLock { $0 } == 0)
        #expect(events == [
            .text("Partial answer"),
            .console("⏱ модель (шаг 1): 2.00 с"),
            .console("⏱ ход прерван за 9.00 с: фон 0.00 · модель 2.00 · ремонт 7.00 · одобрение 0.00 · "
                     + "инструменты 0.00 · вне этапов 0.00 · оборван на этапе «ремонт»")
        ])
    }
    @Test("A recovered call on a live turn still passes approval and executes once")
    func liveRepairStillExecutes() async throws {
        let fixture = Fixture()
        let repair = ChatTurnToolCallRepairer { _, _, _ in
            let first = fixture.requests.withLock { $0 == 1 }
            let calls = first ? [WebToolCall(name: "read_file", arguments: ["path": "fixture.swift"])] : []
            return (calls, false)
        }
        let engine = TurnEngine(transport: fixture, executor: fixture, approvals: fixture, repairer: repair)
        let completion = try await engine.run(TurnRequest(messages: [], model: "fixture", toolMessageStyle: .text),
                                              maxIterations: 2) { _ in }
        #expect(completion == .finalAnswer)
        #expect(fixture.requests.withLock { $0 } == 2)
        #expect(fixture.approvals.withLock { $0 } == 1)
        #expect(fixture.executions.withLock { $0 } == 1)
    }

}
