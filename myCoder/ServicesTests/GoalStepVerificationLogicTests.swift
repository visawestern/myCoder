import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Goal step verification")
struct GoalStepVerificationLogicTests {

    @Test("the last STATUS marker wins")
    func lastStatusWins() {
        let text = "Earlier I thought STATUS: COMPLETE but rechecked.\nSTATUS: INCOMPLETE: parser still lacks a guard"
        #expect(GoalStepVerificationLogic.workerStatus(from: text)
            == .incomplete("parser still lacks a guard"))
    }

    @Test("status parsing is case-insensitive")
    func caseInsensitive() {
        #expect(GoalStepVerificationLogic.workerStatus(from: "status: complete") == .complete)
    }

    @Test("no status is unparsed")
    func unparsed() {
        #expect(GoalStepVerificationLogic.workerStatus(from: "looks fine to me") == .unparsed)
        #expect(GoalStepVerificationLogic.workerStatus(from: "STATUS: maybe") == .unparsed)
    }

    @Test("a quoted status inside the status line does not override the real one (F-GO-9)")
    func quotedStatusInSameLine() {
        #expect(GoalStepVerificationLogic.workerStatus(
            from: "STATUS: INCOMPLETE: claim 'STATUS: COMPLETE' is false")
            == .incomplete("claim 'STATUS: COMPLETE' is false"))
    }

    @Test("expanding uppercase before the marker does not shift or trap (F-ET-11)")
    func expandingUppercaseBeforeMarker() {
        #expect(GoalStepVerificationLogic.workerStatus(from: "ﬁ STATUS: COMPLETE") == .complete)
        #expect(GoalStepVerificationLogic.workerStatus(from: "ß STATUS:") == .unparsed)
        #expect(GoalStepVerificationLogic.workerStatus(from: "ß STATUS: INCOMPLETE: kaputt")
            == .incomplete("kaputt"))
    }

    @Test("done requires both the worker claim and the verifier")
    func bothMustAgree() {
        #expect(GoalStepVerificationLogic.decision(
            workerText: "STATUS: COMPLETE", verifierText: "VERDICT: PASS")
            == .stepDone(note: "verified complete"))
        #expect(GoalStepVerificationLogic.decision(
            workerText: "STATUS: COMPLETE", verifierText: "VERDICT: FAIL: not in the code")
            == .keepOpen(note: "not in the code"))
        #expect(GoalStepVerificationLogic.decision(
            workerText: "STATUS: INCOMPLETE: half done", verifierText: "VERDICT: PASS")
            == .keepOpen(note: "half done"))
        #expect(GoalStepVerificationLogic.decision(
            workerText: "no marker", verifierText: "VERDICT: PASS")
            == .keepOpen(note: "the worker did not report a status"))
    }

    @Test("a verifier without a verdict keeps the step open")
    func verifierGarbage() {
        if case .keepOpen = GoalStepVerificationLogic.decision(
            workerText: "STATUS: COMPLETE", verifierText: "seems ok") {
            // expected
        } else {
            Issue.record("an unparsed verdict must not mark the step done")
        }
    }

    @Test("prompts carry the step and demand the machine markers")
    func prompts() {
        let worker = GoalStepVerificationLogic.workerPrompt(goalTitle: "G", stepTitle: "S")
        #expect(worker.contains("G") && worker.contains("S"))
        #expect(worker.contains("STATUS: COMPLETE"))
        let verifier = GoalStepVerificationLogic.verifierPrompt(
            goalTitle: "G", stepTitle: "S", workerReport: "report")
        #expect(verifier.contains("VERDICT: PASS"))
        #expect(verifier.contains("report"))
    }
}
