import Testing
import Foundation
@testable import MyCoderCore

@Suite("Доказательства выполнения пунктов плана (книга, п. 1.5)")
struct PlanCompletionEvidenceLogicTests {

    private func item(_ id: String, _ title: String, _ status: String) -> PlanEvidenceItem {
        PlanEvidenceItem(id: id, title: title, status: status)
    }

    @Test("completed без вызовов отклоняется и возвращается в in_progress")
    func completedWithoutEvidence() {
        let decision = PlanCompletionEvidenceLogic.decide(
            previous: [item("1", "Research", "in_progress")],
            proposed: [item("1", "Research", "completed")],
            evidencedIDs: [])
        #expect(decision.accepted.first?.status == "in_progress")
        #expect(decision.rejections.count == 1)
        #expect(decision.rejections.first?.reason.contains("no tool work") == true)
        #expect(PlanCompletionEvidenceLogic.rejectionMessage(decision.rejections)
            .contains("NOT completed without evidence"))
    }

    @Test("completed после реального вызова принимается")
    func completedWithEvidence() {
        let decision = PlanCompletionEvidenceLogic.decide(
            previous: [item("1", "Research", "in_progress")],
            proposed: [item("1", "Research", "completed")],
            evidencedIDs: ["1"])
        #expect(decision.accepted.first?.status == "completed")
        #expect(decision.rejections.isEmpty)
    }

    @Test("Уже завершённый пункт не перепроверяется")
    func alreadyCompleted() {
        let decision = PlanCompletionEvidenceLogic.decide(
            previous: [item("1", "Done", "completed")],
            proposed: [item("1", "Done", "completed")],
            evidencedIDs: [])
        #expect(decision.rejections.isEmpty)
        #expect(decision.accepted.first?.status == "completed")
    }

    @Test("Browser verification без скриншота отклоняется, со скриншотом принимается")
    func browserVerification() {
        #expect(PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: "Browser verification"))
        #expect(PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: "Проверка в браузере"))
        #expect(!PlanCompletionEvidenceLogic.requiresBrowserScreenshot(title: "Write tests"))
        let without = PlanCompletionEvidenceLogic.decide(
            previous: [item("b", "Browser verification", "in_progress")], proposed: [item("b", "Browser verification", "completed")],
            evidencedIDs: ["b"], browserScreenshotIDs: [])
        #expect(without.accepted.first?.status == "in_progress")
        #expect(without.rejections.first?.reason.contains("screenshot") == true)
        let with = PlanCompletionEvidenceLogic.decide(
            previous: [item("b", "Browser verification", "in_progress")], proposed: [item("b", "Browser verification", "completed")],
            evidencedIDs: ["b"], browserScreenshotIDs: ["b"])
        #expect(with.accepted.first?.status == "completed")
    }

    @Test("Порядок и прочие статусы не меняются")
    func orderPreserved() {
        let proposed = [item("1", "A", "pending"), item("2", "B", "completed"), item("3", "C", "in_progress")]
        let decision = PlanCompletionEvidenceLogic.decide(
            previous: [], proposed: proposed, evidencedIDs: [])
        #expect(decision.accepted.map(\.id) == ["1", "2", "3"])
        #expect(decision.accepted.map(\.status) == ["pending", "in_progress", "in_progress"])
    }
}
