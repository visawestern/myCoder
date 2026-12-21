import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Repair incidence and measured timeout")
struct ToolCallRepairIncidenceTests {
    private enum Step: Sendable {
        case reply(String, retry: Bool = false)
        case startupCancellation
        case streamCancellation
    }

    private actor Transport: ChatTransport {
        private var pending: [Step]
        private(set) var requests: [TurnRequest] = []

        init(_ steps: [Step]) { pending = steps }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.append(request)
            let step = pending.removeFirst()
            if case .startupCancellation = step { throw CancellationError() }
            return AsyncThrowingStream { stream in
                switch step {
                case .reply(let text, let retry):
                    if retry {
                        stream.yield(.retryWaiting(attempt: 1, until: Date(timeIntervalSince1970: 1)))
                    }
                    stream.yield(.text(text))
                    stream.yield(.finish(reason: "stop"))
                    stream.finish()
                case .streamCancellation, .startupCancellation:
                    stream.finish(throwing: CancellationError())
                }
            }
        }
    }

    private final class NoTools: TurnApprovalGate, TurnToolExecuting, Sendable {
        let attempts = Mutex(0)

        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            attempts.withLock { $0 += 1 }
            return .deny(reason: "Unexpected tool")
        }

        func execute(_ call: WebToolCall) async -> String {
            attempts.withLock { $0 += 1 }
            return "Unexpected tool"
        }
    }

    @Test("One started turn across retries, with a 45s repair and exactly one continuation hint")
    func timeoutAccountsForElapsedRepairAndOneTurn() async throws {
        let clock = Mutex(Date(timeIntervalSince1970: 1_000))
        let stats = ToolCallRepairStats()
        let lines = Mutex<[String]>([])
        let starts = Mutex(0)
        let tools = NoTools()
        let model = "fixture-model"
        let turnID = "timeout-turn"
        let context = ToolCallRepairContext(
            sessionID: nil, model: model, turnID: turnID, language: .english, stats: stats,
            now: { clock.withLock { $0 } },
            log: { line in lines.withLock { $0.append(line) } })
        let repairer = ChatTurnToolCallRepairer(onTurnStarted: {
            starts.withLock { $0 += 1 }
            await stats.recordStartedTurn(model: model, turnID: turnID)
        }) { response, _, _ in
            guard response == "One moment." else { return ([], false) }
            let outcome = await ToolCallRepairTrace.run(
                stage: .internalModel, wantsRepair: true, finishReason: "stop", timeout: 45, context: context
            ) {
                clock.withLock { $0 = $0.addingTimeInterval(45) }
                return .timedOut
            }
            return (outcome.calls, outcome == .timedOut)
        }
        let transport = Transport([.reply("One moment.", retry: true), .reply("Done.")])
        let engine = TurnEngine(transport: transport, executor: tools, approvals: tools, repairer: repairer,
                                now: { clock.withLock { $0 } })
        let completion = try await engine.run(
            TurnRequest(messages: [], model: model, toolMessageStyle: .text)
        ) { event in
            if case .console(let line) = event { lines.withLock { $0.append(line) } }
        }
        #expect(completion == .finalAnswer)
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.last?.messages.filter { $0.content == ToolCallRepairTrace.timeoutHint }.count == 1)
        #expect(starts.withLock { $0 } == 1)
        #expect(tools.attempts.withLock { $0 } == 0)
        let counts = await stats.incidence(model: model)
        #expect(counts.started == 1 && counts.repaired == 1)
        let trace = lines.withLock { $0 }
        #expect(trace.contains { $0.contains("repair timeout 45 s (spent 45.0 s)") && $0.contains("1/1") })
        #expect(trace.contains { $0.contains("ремонт 45.00") && $0.contains("вне этапов 0.00") })
    }

    @Test("Distinct started turns, post-stream cancellation, model and environment isolation")
    func incidenceDeduplicatesWithExplicitStartBoundary() async throws {
        let stats = ToolCallRepairStats()
        let separateEnvironment = ToolCallRepairStats()
        let tools = NoTools()

        func run(_ step: Step, model: String, turnID: String, stats: ToolCallRepairStats) async throws {
            let recording = ChatTurnToolCallRepairer(onTurnStarted: {
                await stats.recordStartedTurn(model: model, turnID: turnID)
            }) { _, _, _ in
                Issue.record("A native or cancelled turn should not invoke the repairer")
                return ([], false)
            }
            let engine = TurnEngine(transport: Transport([step]), executor: tools, approvals: tools,
                                    repairer: recording)
            try await engine.run(TurnRequest(messages: [], model: model, tools: [])) { _ in }
        }

        try await run(.reply("Done."), model: "a", turnID: "clean", stats: stats)
        try await run(.reply("Done."), model: "a", turnID: "clean", stats: stats)
        await #expect(throws: CancellationError.self) {
            try await run(.startupCancellation, model: "a", turnID: "before", stats: stats)
        }
        await #expect(throws: CancellationError.self) {
            try await run(.streamCancellation, model: "a", turnID: "after", stats: stats)
        }
        await stats.recordRepair(model: "a", turnID: "after")
        await stats.recordRepair(model: "a", turnID: "after")

        try await run(.reply("Done."), model: "b", turnID: "clean", stats: stats)
        try await run(.reply("Done."), model: "a", turnID: "other", stats: separateEnvironment)
        let a = await stats.incidence(model: "a")
        let b = await stats.incidence(model: "b")
        let other = await separateEnvironment.incidence(model: "a")
        #expect(a.started == 2 && a.repaired == 1)
        #expect(b.started == 1 && b.repaired == 0)
        #expect(other.started == 1 && other.repaired == 0)
        #expect(tools.attempts.withLock { $0 } == 0)
    }

    private actor ResponseScript: ChatTransport {
        private var script: [[TransportEvent]]
        private(set) var requests: [TurnRequest] = []

        init(_ script: [[TransportEvent]]) { self.script = script }

        func stream(_ request: TurnRequest) async throws -> AsyncThrowingStream<TransportEvent, Error> {
            requests.append(request)
            let events = script.isEmpty ? [] : script.removeFirst()
            return AsyncThrowingStream { stream in
                for event in events { stream.yield(event) }
                stream.finish()
            }
        }
    }

    @Test("The actual responder owns the ratio; identical model names are distinct across providers",
          arguments: [false, true])
    func responseOriginCohorts(missingNextOrigin: Bool) async throws {
        let stats = ToolCallRepairStats()
        let log = Mutex<[String]>([])
        let primary = ToolCallRepairSource(providerID: "primary", modelID: "same-model")
        let backup = ToolCallRepairSource(providerID: "backup", modelID: "same-model")
        let broken = String(repeating: "\u{0060}", count: 3) + "tool\n"
            + #"{"input":"list_dir","params":{"path":"."}}"# + "\n" + String(repeating: "\u{0060}", count: 3)
        let next: [TransportEvent] = missingNextOrigin
            ? [.text(broken), .finish(reason: "stop")]
            : [.text("Final answer"), .repairResponseOrigin(primary), .finish(reason: "stop")]
        let script = ResponseScript([
            [.notice("primary temporarily unavailable"), .text(broken),
             .repairResponseOrigin(backup), .finish(reason: "stop")],
            next,
            [.text("Final answer"), .repairResponseOrigin(backup), .finish(reason: "stop")]
        ])
        let context = ToolCallRepairContext(
            sessionID: nil, model: "same-model", turnID: "fixture", language: .english,
            stats: stats, log: { line in log.withLock { $0.append(line) } })
        let service = ToolCallRepairService(roleTarget: { nil }, journal: { _ in }, context: context)
        let tools = NoTools()
        let repairs = Mutex(0)
        let engine = TurnEngine(transport: script, executor: tools, approvals: tools,
                                repairer: service.engineRepairer { _ in
                                    repairs.withLock { $0 += 1 }
                                    throw URLError(.timedOut)
                                })
        _ = try await engine.run(TurnRequest(messages: [], model: "same-model", toolMessageStyle: .text)) { _ in }
        let actual = await stats.incidence(model: "same-model", source: backup)
        let other = await stats.incidence(model: "same-model", source: primary)
        let requested = await stats.incidence(model: "same-model")
        let requests = await script.requests
        let trace = log.withLock { $0 }
        #expect(actual.started == 1 && actual.repaired == 1)
        #expect(other.started == (missingNextOrigin ? 0 : 1) && other.repaired == 0)
        #expect(requested.started == 1 && requested.repaired == 1)
        #expect(repairs.withLock { $0 } == (missingNextOrigin ? 2 : 1))
        #expect(trace.filter { $0.contains("responding provider/model backup/same-model: 1/1") }.count == 1)
        #expect(trace.filter { $0.contains("requested model same-model: 1/1") }.count == (missingNextOrigin ? 1 : 0))
        #expect(requests.count >= 2 && requests.allSatisfy { $0.model == "same-model" })
        #expect(tools.attempts.withLock { $0 } == 0)
    }

}
