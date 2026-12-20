import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("1.8 · Captured API primary presentation")
struct DirectRotationPresentationTests {
    private let a = ModelAssignment(providerID: "provider-a", modelID: "same-model")
    private let b = ModelAssignment(providerID: "provider-b", modelID: "same-model")

    @Test("Captured A is visible even when only selected B is in the backup list")
    func primaryIsNotTheChooser() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let turn = phases.begin(sessionID: "one", assistantID: "same-assistant")
        display.capture(providerID: a.providerID, modelID: a.modelID, turn: turn, phases: phases)
        let chooser = b
        let backupOrder = [chooser]
        let captured = display.primary(for: "one", phases: phases)
        #expect(captured == a)
        #expect(ModelRoutingSwitchesLogic.standalonePrimary(captured, backups: backupOrder) == a)
        #expect(ModelRoutingSwitchesLogic.standalonePrimary(captured, backups: [b, a]) == nil)
        #expect(display.primary(for: "other", phases: phases) == nil)
    }

    @Test("Stop hides the captured model; stale release or capture cannot affect a replacement")
    func stopAndReplacement() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let stopped = phases.begin(sessionID: "one", assistantID: "same-assistant")
        display.capture(providerID: a.providerID, modelID: a.modelID, turn: stopped, phases: phases)
        #expect(phases.move(to: .cancelled, for: stopped))
        #expect(display.primary(for: "one", phases: phases) == nil)
        let replacement = phases.begin(sessionID: "one", assistantID: "same-assistant")
        display.capture(providerID: b.providerID, modelID: b.modelID, turn: replacement, phases: phases)
        display.release(turn: stopped)
        display.capture(providerID: a.providerID, modelID: a.modelID, turn: stopped, phases: phases)
        #expect(display.primary(for: "one", phases: phases) == b)
        display.release(turn: replacement)
        #expect(display.primary(for: "one", phases: phases) == nil)
    }

    @Test("A projectless turn and named chat do not share visible identity")
    func projectlessIsNotAnotherChat() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let projectless = phases.begin(sessionID: nil, assistantID: nil)
        let named = phases.begin(sessionID: "two", assistantID: nil)
        display.capture(providerID: a.providerID, modelID: a.modelID, turn: projectless, phases: phases)
        display.capture(providerID: b.providerID, modelID: b.modelID, turn: named, phases: phases)
        #expect(display.primary(for: nil, phases: phases) == a)
        #expect(display.primary(for: "two", phases: phases) == b)
        display.release(turn: named)
        #expect(display.primary(for: nil, phases: phases) == a)
        #expect(display.primary(for: "two", phases: phases) == nil)
    }

    private func begin(_ sessionID: String?, with primary: ModelAssignment,
                       display: DirectRotationPresentation, phases: TurnPhaseCenter) -> TurnPhaseCenter.Turn {
        let turn = phases.begin(sessionID: sessionID, assistantID: "fixture-shared-id")
        display.capture(providerID: primary.providerID, modelID: primary.modelID, turn: turn, phases: phases)
        #expect(phases.move(to: .requesting, for: turn))
        return turn
    }

    @Test("Two chats retain their own last accepted answer even for the same model name")
    func answeredBadgeBelongsToTheSelectedChat() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let chatA = begin("chat-a", with: a, display: display, phases: phases)
        let chatC = begin("chat-c", with: a, display: display, phases: phases)

        #expect(phases.move(to: .finished, for: chatA))
        display.recordCompleted(a, for: chatA, didWriteOwnAssistant: true, phases: phases)
        display.release(turn: chatA)
        #expect(display.lastCompletedAnswer(for: "chat-c") == nil)

        #expect(phases.move(to: .finished, for: chatC))
        display.recordCompleted(b, for: chatC, didWriteOwnAssistant: true, phases: phases)
        display.release(turn: chatC)
        #expect(display.lastCompletedAnswer(for: "chat-a") == a)
        #expect(display.lastCompletedAnswer(for: "chat-c") == b)
        #expect(display.lastCompletedAnswer(for: "unseen") == nil)
        #expect(display.lastCompletedAnswer(for: nil) == nil)
        #expect(ModelRoutingSwitchesLogic.sameModel(a, b) == false)
    }

    @Test("Stop, failed completion, rejected binding and old callbacks cannot replace an answer")
    func rejectionAndLateAnswersAreInvisible() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let previous = begin("chat-a", with: a, display: display, phases: phases)
        #expect(phases.move(to: .finished, for: previous))
        display.recordCompleted(a, for: previous, didWriteOwnAssistant: true, phases: phases)
        display.release(turn: previous)

        for status in [TurnPhase.failed(reason: "synthetic failure"), .cancelled] {
            let turn = begin("chat-a", with: a, display: display, phases: phases)
            display.recordCompleted(b, for: turn, didWriteOwnAssistant: true, phases: phases)
            #expect(display.lastCompletedAnswer(for: "chat-a") == a)
            #expect(phases.move(to: status, for: turn))
            display.recordCompleted(b, for: turn, didWriteOwnAssistant: true, phases: phases)
            #expect(display.lastCompletedAnswer(for: "chat-a") == a)
        }

        let noWrite = begin("chat-a", with: a, display: display, phases: phases)
        #expect(phases.move(to: .finished, for: noWrite))
        display.recordCompleted(b, for: noWrite, didWriteOwnAssistant: false, phases: phases)
        #expect(display.lastCompletedAnswer(for: "chat-a") == a)

        let replacement = begin("chat-a", with: a, display: display, phases: phases)
        display.release(turn: noWrite)
        #expect(phases.move(to: .finished, for: replacement))
        display.recordCompleted(b, for: replacement, didWriteOwnAssistant: true, phases: phases)
        display.recordCompleted(a, for: noWrite, didWriteOwnAssistant: true, phases: phases)
        display.recordCompleted(a, for: replacement, didWriteOwnAssistant: true, phases: phases)
        #expect(display.lastCompletedAnswer(for: "chat-a") == b)
    }

    @Test("History is bounded and does not retain an unassigned turn")
    func completedHistoryBound() {
        let phases = TurnPhaseCenter()
        let display = DirectRotationPresentation()
        let unassigned = begin(nil, with: a, display: display, phases: phases)
        #expect(phases.move(to: .finished, for: unassigned))
        display.recordCompleted(a, for: unassigned, didWriteOwnAssistant: true, phases: phases)
        #expect(display.lastCompletedAnswer(for: nil) == nil)
        display.release(turn: unassigned)

        for index in 0...128 {
            let turn = begin("chat-\(index)", with: a, display: display, phases: phases)
            #expect(phases.move(to: .finished, for: turn))
            display.recordCompleted(a, for: turn, didWriteOwnAssistant: true, phases: phases)
            display.release(turn: turn)
            phases.remove(sessionID: "chat-\(index)")
        }
        #expect(display.lastCompletedAnswer(for: "chat-0") == nil)
        #expect(display.lastCompletedAnswer(for: "chat-1") == a)
        #expect(display.lastCompletedAnswer(for: "chat-128") == a)
    }
}
