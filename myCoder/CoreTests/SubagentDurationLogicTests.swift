import Testing
import Foundation
@testable import MyCoderCore

@Suite("Длительность субагента в списке")
struct SubagentDurationLogicTests {

    private let start = Date(timeIntervalSince1970: 1_000)

    @Test("Работающий считается от старта и тикает")
    func runningTicksFromStart() {
        #expect(SubagentDurationLogic.label(
            createdAt: start, updatedAt: start, isRunning: true,
            now: start.addingTimeInterval(12)) == "12s")
        #expect(SubagentDurationLogic.label(
            createdAt: start, updatedAt: start, isRunning: true,
            now: start.addingTimeInterval(70)) == "1m")
    }

    @Test("Завершённый фиксируется по последнему событию, а не по «сейчас»")
    func finishedUsesLastEvent() {
        #expect(SubagentDurationLogic.label(
            createdAt: start, updatedAt: start.addingTimeInterval(90), isRunning: false,
            now: start.addingTimeInterval(3_600)) == "1m")
    }

    @Test("Время не уходит в минус")
    func neverNegative() {
        #expect(SubagentDurationLogic.label(
            createdAt: start, updatedAt: start.addingTimeInterval(-10), isRunning: false,
            now: start) == "0s")
    }
}
