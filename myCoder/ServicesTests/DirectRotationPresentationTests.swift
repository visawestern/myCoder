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
}
