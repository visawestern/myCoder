import Foundation
import Testing
@testable import myCoder

@Suite("Quit aggregates activity across owned windows")
struct ApplicationQuitGateTests {
    @Test func unfocusedGenerationRequiresOneDecision() {
        let isGenerating = ApplicationQuitGate.hasLiveGeneration(windowActivity: [false, true])
        #expect(isGenerating)
        #expect(ApplicationQuitGate.hasLiveGeneration(windowActivity: [true, false]))
        #expect(!ApplicationQuitGate.hasLiveGeneration(windowActivity: [false, false]))
        #expect(!ApplicationQuitGate.hasLiveGeneration(windowActivity: []))

        var gate = ApplicationQuitGate()
        let first = gate.request(needsConfirmation: isGenerating)
        guard case .confirm(let token) = first else {
            Issue.record("A generating background window must defer quit")
            return
        }
        #expect(gate.hasPendingDecision)
        let repeated = gate.request(needsConfirmation: false)
        #expect(repeated == .existingConfirmation)
        let wrongReply = gate.beginReply(UUID())
        let firstReply = gate.beginReply(token)
        #expect(!wrongReply)
        #expect(firstReply)
        #expect(gate.hasPendingDecision)
        let activeReentry = gate.request(needsConfirmation: true)
        let idleReentry = gate.request(needsConfirmation: false)
        let duplicateReply = gate.beginReply(token)
        let unrelatedFinish = gate.finishReply(UUID())
        let finish = gate.finishReply(token)
        #expect(activeReentry == .existingConfirmation)
        #expect(idleReentry == .existingConfirmation)
        #expect(!duplicateReply)
        #expect(!unrelatedFinish)
        #expect(finish)
        #expect(!gate.hasPendingDecision)
        let duplicateFinish = gate.finishReply(token)
        let idleRequest = gate.request(needsConfirmation: false)
        #expect(!duplicateFinish)
        #expect(idleRequest == .immediate)
    }

    @Test func oldSheetCannotConsumeNewQuitDecision() {
        var gate = ApplicationQuitGate()
        guard case .confirm(let previous) = gate.request(needsConfirmation: true),
              gate.beginReply(previous),
              gate.finishReply(previous),
              case .confirm(let current) = gate.request(needsConfirmation: true) else {
            Issue.record("Each finished decision must release the gate for the next attempt")
            return
        }
        #expect(previous != current)
        let staleReply = gate.beginReply(previous)
        #expect(!staleReply)
        let staleFinishBeforeReply = gate.finishReply(previous)
        #expect(!staleFinishBeforeReply)
        #expect(gate.hasPendingDecision)
        let currentReply = gate.beginReply(current)
        #expect(currentReply)
        let staleFinishDuringReply = gate.finishReply(previous)
        let currentFinish = gate.finishReply(current)
        #expect(!staleFinishDuringReply)
        #expect(currentFinish)
        #expect(!gate.hasPendingDecision)
    }
}
