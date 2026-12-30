import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Exact actual goal terminal owner")
struct GoalReviewTerminalReceiptTests {
    @Test("Only the actual terminal matches its original chat; genuine Stop/error never borrow a prior success",
          arguments: [TurnPhase.finished, .cancelled, .failed(reason: "Synthetic failure")])
    func actualTerminal(phase: TurnPhase) throws {
        let center = TurnPhaseCenter()
        let completed = center.begin(sessionID: "A", assistantID: "terminal")
        try #require(center.move(to: .requesting, for: completed))
        #expect(GoalReviewTerminalReceipt.capture(completed, phases: center) == nil)
        try #require(center.move(to: phase, for: completed))
        let receipt = try #require(GoalReviewTerminalReceipt.capture(completed, phases: center))
        let earlier = Message(id: "earlier", role: .assistant, content: "Earlier answer", isFinished: true)
        let actual = Message(id: "terminal", role: .assistant, content: "Actual terminal", isFinished: true)
        let later = Message(id: "later", role: .user, content: "New request")
        #expect(receipt.phase == phase && receipt.currentRow(sessionID: "A", phases: center, messages: [earlier, actual])?.id == "terminal")
        #expect(receipt.currentRow(sessionID: "A", phases: center, messages: [earlier]) == nil)
        #expect(receipt.currentRow(sessionID: "A", phases: center, messages: [earlier, actual, later]) == nil)
        let other = center.begin(sessionID: "B", assistantID: "terminal")
        try #require(center.move(to: .requesting, for: other))
        try #require(center.move(to: phase, for: other))
        #expect(receipt.currentRow(sessionID: "B", phases: center, messages: [actual]) == nil)
        #expect(receipt.currentRow(sessionID: "A", phases: center, messages: [actual])?.id == "terminal")
        let replaced = center.begin(sessionID: "A", assistantID: "terminal")
        try #require(center.move(to: .requesting, for: replaced))
        try #require(center.move(to: phase, for: replaced))
        #expect(receipt.currentRow(sessionID: "A", phases: center, messages: [actual]) == nil)
        #expect(GoalReviewTerminalReceipt.capture(completed, phases: center) == nil)
    }
}
