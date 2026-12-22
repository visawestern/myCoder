import Foundation
import Synchronization
import Testing
import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("MiMo timing follows one scoped terminal receipt")
struct MiMoTurnTimingTests {
    private final class Clock: Sendable {
        private let time = Mutex(Date(timeIntervalSinceReferenceDate: 100))
        var now: Date { time.withLock { $0 } }
        func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
    }

    private struct NoTools: TurnToolExecuting, TurnApprovalGate {
        func approve(tool: String, arguments: [String: String]) async -> TurnApprovalVerdict {
            Issue.record("No tool may be proposed by this fixture")
            return .deny(reason: "fixture")
        }
        func execute(_ call: WebToolCall) async -> String {
            Issue.record("No tool may run in this fixture")
            return ""
        }
    }

    @Test("Queue, preparation, server reply, local repair and final SSE wait share one ledger",
          arguments: [false, true])
    func usesOneUserLedger(stops: Bool) async throws {
        let clock = Clock()
        let queued = TurnTimeline.QueueStart(now: clock.now)
        clock.advance(6)
        let timeline = TurnTimeline(queuedSince: queued, now: { clock.now })
        let center = TurnPhaseCenter()
        let turn = center.begin(sessionID: "chat", assistantID: "reply")
        var receipts: [String] = []
        #expect(center.observeTerminal(for: turn) { phase in
            if phase != .finished { timeline.markInterruption() }
            if let line = timeline.summary(completed: phase == .finished) { receipts.append(line) }
        })
        #expect(center.move(to: .requesting, for: turn))
        timeline.beginPreparation()
        clock.advance(4)
        timeline.beginServerWait()
        clock.advance(7)
        let fence = String(repeating: "\u{0060}", count: 3)
        let initial = fence + "tool\n" + #"{"input":"list_dir","params":{"path":"."}}"# + "\n" + fence
        let retries = Mutex<[String]>([])
        let console = Mutex<[String]>([])
        let transport = SessionLoopTransport(firstResponse: initial) { recovery in
            retries.withLock { $0.append(recovery) }
            clock.advance(3)
            return "Final answer"
        }
        let service = ToolCallRepairService(roleTarget: { nil }, journal: { _ in },
            context: ToolCallRepairContext(sessionID: "chat", model: "fixture", turnID: "reply", language: .english,
                stats: ToolCallRepairStats(), now: { clock.now },
                log: { line in console.withLock { $0.append(line) } }))
        let tools = NoTools()
        let engine = TurnEngine(transport: transport, executor: tools, approvals: tools,
                                repairer: service.engineRepairer { _ in
                                    clock.advance(45)
                                    throw URLError(.timedOut)
                                }, now: { clock.now })
        let completion = try await engine.run(
            TurnRequest(messages: [], model: "fixture", toolMessageStyle: .text), userTimeline: timeline
        ) { event in
            if case .console(let line) = event { console.withLock { $0.append(line) } }
        }
        #expect(completion == .finalAnswer)
        // A malformed closed block has more specific feedback than the generic timeout hint.
        let feedback = "Your previous tool call was NOT executed: its JSON was invalid. " +
            "Re-emit the COMPLETE tool call block with valid arguments, then stop and wait for its result."
        #expect(retries.withLock { $0 } == [feedback])
        #expect(console.withLock { $0.contains { $0.contains("repair timeout 45 s (spent 45.0 s)") } })
        #expect(console.withLock { !$0.contains { $0.contains("ход завершён за") } })
        timeline.beginServerWait()
        clock.advance(3)
        timeline.beginServerWait() // SSE reconnect does not restart timing.
        clock.advance(2)
        if !stops {
            timeline.beginDelivery()
            clock.advance(1)
        }
        #expect(center.move(to: stops ? .cancelled : .finished, for: turn))
        #expect(!center.move(to: .finished, for: turn))
        let receipt = try #require(receipts.first)
        #expect(receipts.count == 1)
        #expect(receipt.contains(stops ? "ход прерван за 70.00" : "ход завершён за 71.00"))
        #expect(receipt.contains("ожидание в очереди 6.00 · контекст и подготовка 4.00"))
        #expect(receipt.contains("ответ и ожидание MiMo 12.00 · модель 3.00 · ремонт 45.00"))
        #expect(receipt.contains("вне этапов 0.00"))
        #expect(receipt.contains(stops ? "оборван на этапе «ответ и ожидание MiMo»" : "запись результата 1.00"))
        #expect(timeline.summary(completed: true) == nil)
    }

    @Test("Busy retry transfers only its own receipt; a stale callback cannot settle it")
    func busyRetryPreservesReceipt() throws {
        let clock = Clock()
        let timeline = TurnTimeline(now: { clock.now })
        let center = TurnPhaseCenter()
        let first = center.begin(sessionID: "chat", assistantID: "reply")
        let other = center.begin(sessionID: "other", assistantID: "reply")
        var receipts: [String] = []
        var unrelatedTerminals = 0
        #expect(center.observeTerminal(for: first) { phase in
            if let line = timeline.summary(completed: phase == .finished) { receipts.append(line) }
        })
        #expect(center.observeTerminal(for: other) { _ in unrelatedTerminals += 1 })
        #expect(center.move(to: .requesting, for: first))
        timeline.beginServerWait()
        clock.advance(2)
        #expect(center.move(to: .retrying(attempt: 2, at: .now), for: first))
        clock.advance(1)
        let retry = center.begin(sessionID: "chat", assistantID: "reply", continuing: first)
        #expect(center.move(to: .requesting, for: retry))
        #expect(!center.move(to: .finished, for: first))
        #expect(receipts.isEmpty && unrelatedTerminals == 0)
        timeline.beginPreparation()
        clock.advance(4)
        timeline.beginServerWait()
        clock.advance(3)
        #expect(center.move(to: .finished, for: retry))
        let receipt = try #require(receipts.first)
        #expect(receipts.count == 1 && unrelatedTerminals == 0)
        #expect(receipt.contains("ход завершён за 10.00 с: контекст и подготовка 4.00"))
        #expect(receipt.contains("ответ и ожидание MiMo 6.00"))
        #expect(receipt.contains("вне этапов 0.00"))
        #expect(center.move(to: .cancelled, for: other))
        #expect(unrelatedTerminals == 1)
    }

    @Test("Only the previous owning lease can transfer its receipt; deletion never records again")
    func excludesOldOrDeletedScope() {
        let center = TurnPhaseCenter()
        let first = center.begin(sessionID: "first", assistantID: "row")
        let second = center.begin(sessionID: "second", assistantID: "row")
        var cancelled: [TurnPhase] = []
        var other: [TurnPhase] = []
        #expect(center.observeTerminal(for: first) { cancelled.append($0) })
        #expect(center.observeTerminal(for: second) { other.append($0) })
        let replacement = center.begin(sessionID: "first", assistantID: "row", continuing: second)
        #expect(cancelled == [.cancelled] && other.isEmpty)
        #expect(!center.observeTerminal(for: first) { _ in Issue.record("old lease") })
        #expect(center.observeTerminal(for: replacement) { _ in Issue.record("deleted lease") })
        center.remove(sessionID: "first")
        #expect(!center.move(to: .cancelled, for: replacement))
        center.reset()
        #expect(other.isEmpty)
    }

    @Test("Role-graph correction retains the user timer and reports one wall interval")
    func roleCorrectionKeepsOriginalTimeline() throws {
        let clock = Clock()
        let queued = TurnTimeline.QueueStart(now: clock.now)
        clock.advance(2)
        let timeline = TurnTimeline(queuedSince: queued, now: { clock.now })
        let center = TurnPhaseCenter()
        let first = center.begin(sessionID: "same-chat", assistantID: "initial")
        var receipts: [String] = []
        #expect(center.observeTerminal(for: first) { phase in
            if let line = timeline.summary(completed: phase == .finished) { receipts.append(line) }
        })
        timeline.beginPreparation()
        clock.advance(3)
        timeline.beginRoutedWork()
        clock.advance(13)
        let correction = center.begin(sessionID: "same-chat", assistantID: "correction", continuing: first)
        #expect(!center.move(to: .finished, for: first))
        #expect(receipts.isEmpty)
        clock.advance(7)
        #expect(center.move(to: .requesting, for: correction))
        #expect(center.move(to: .finished, for: correction))
        #expect(receipts.count == 1)
        let line = try #require(receipts.first)
        #expect(line.contains("ход завершён за 25.00 с: ожидание в очереди 2.00 · контекст и подготовка 3.00"))
        #expect(line.contains("выполнение по ролям 20.00"))
        #expect(line.contains("вне этапов 0.00"))
    }

}
