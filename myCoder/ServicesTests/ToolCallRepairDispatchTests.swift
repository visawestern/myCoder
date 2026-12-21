import Foundation
import Synchronization
import Testing
@testable import MyCoderServices

@Suite("Repair starts only if the turn still owns the request after the console receipt")
struct ToolCallRepairDispatchTests {
    private final class Fixture: Sendable {
        let stats = ToolCallRepairStats()
        let lines = Mutex<[String]>([])
        let operationCount = Mutex(0)

        /// - Input: whether Stop arrives in the start receipt.
        /// - Output: an isolated repair context with an already started turn.
        /// - What: reproduces Stop exactly, without a provider or real-time sleeps.
        /// - Dependencies: ToolCallRepairStats, ToolCallRepairContext.
        func context(stopInReceipt: Bool) async -> ToolCallRepairContext {
            await stats.recordStartedTurn(model: "fixture", turnID: "turn")
            return ToolCallRepairContext(
                sessionID: nil, model: "fixture", turnID: "turn", language: .english,
                stats: stats, now: { Date(timeIntervalSince1970: 1) }, log: { line in
                    self.lines.withLock { $0.append(line) }
                    if stopInReceipt, line.contains("repair started") {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                })
        }
    }

    @Test("Stop while the start receipt is emitted: no operation, no counted repair",
          arguments: [false, true])
    func stopBeforeRepairDispatch(secondaryRole: Bool) async {
        let fixture = Fixture()
        let context = await fixture.context(stopInReceipt: true)
        let outcome = await Task {
            await ToolCallRepairTrace.run(
                stage: secondaryRole ? .toolCallRole : .internalModel, wantsRepair: true,
                finishReason: "stop", timeout: 45, context: context
            ) {
                fixture.operationCount.withLock { $0 += 1 }
                return .noCalls
            }
        }.value
        #expect(outcome == .failed("cancelled"))
        #expect(fixture.operationCount.withLock { $0 } == 0)
        let counts = await fixture.stats.incidence(model: "fixture")
        #expect(counts.started == 1 && counts.repaired == 0)
        let lines = fixture.lines.withLock { $0 }
        #expect(lines.count == 2)
        #expect(lines.last?.contains("cancelled") == true)
        #expect(lines.last?.contains("0/1") == true)
    }

    @Test("Stop after dispatch remains an attempted repair")
    func stopDuringRepairDispatch() async {
        let fixture = Fixture()
        let context = await fixture.context(stopInReceipt: false)
        let outcome = await Task {
            await ToolCallRepairTrace.run(
                stage: .internalModel, wantsRepair: true,
                finishReason: "stop", timeout: 45, context: context
            ) {
                fixture.operationCount.withLock { $0 += 1 }
                withUnsafeCurrentTask { $0?.cancel() }
                return ToolCallRepairTrace.outcome(for: CancellationError())
            }
        }.value
        #expect(outcome == .failed("cancelled"))
        #expect(fixture.operationCount.withLock { $0 } == 1)
        let counts = await fixture.stats.incidence(model: "fixture")
        #expect(counts.started == 1 && counts.repaired == 1)
        #expect(fixture.lines.withLock { $0.last?.contains("1/1") } == true)
    }
}
