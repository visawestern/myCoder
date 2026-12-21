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
        #expect(gate.awaitsConfirmation)
        let repeated = gate.request(needsConfirmation: false)
        #expect(repeated == .existingConfirmation)
        let wrongReply = gate.consume(UUID())
        let firstReply = gate.consume(token)
        #expect(!wrongReply)
        #expect(firstReply)
        #expect(!gate.awaitsConfirmation)
        let duplicateReply = gate.consume(token)
        let idleRequest = gate.request(needsConfirmation: false)
        #expect(!duplicateReply)
        #expect(idleRequest == .immediate)
    }

    @Test func oldSheetCannotConsumeNewQuitDecision() {
        var gate = ApplicationQuitGate()
        guard case .confirm(let previous) = gate.request(needsConfirmation: true),
              gate.consume(previous),
              case .confirm(let current) = gate.request(needsConfirmation: true) else {
            Issue.record("Each finished decision must release the gate for the next attempt")
            return
        }
        #expect(previous != current)
        let staleReply = gate.consume(previous)
        #expect(!staleReply)
        #expect(gate.awaitsConfirmation)
        let currentReply = gate.consume(current)
        #expect(currentReply)
        #expect(!gate.awaitsConfirmation)
    }
}
