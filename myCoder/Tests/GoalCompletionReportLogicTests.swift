import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

@Suite("Goal completion report")
struct GoalCompletionReportLogicTests {

    private func item(_ title: String, _ status: UserGoal.PlanItem.Status = .done) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status)
    }

    private func quality(_ title: String, done: Bool = true, score: Int, defects: [String] = []) -> GoalItemQuality {
        GoalItemQuality(title: title, done: done, quality: score, defects: defects)
    }

    // MARK: - Parsing

    @Test("valid JSON parses with clamping")
    func parseValid() {
        let report = GoalCompletionReportLogic.parse("""
        {"items":[
          {"title":"  Parser  ","done":true,"quality":250,"defects":["  slow  "]},
          {"title":"Tests","done":false,"quality":40}
        ]}
        """)
        #expect(report?.items.count == 2)
        #expect(report?.items[0].title == "Parser")
        #expect(report?.items[0].quality == 100)
        #expect(report?.items[0].defects == ["slow"])
        #expect(report?.items[1].done == false)
        #expect(report?.items[1].quality == 40)
    }

    @Test("JSON wrapped in prose is parsed")
    func parseInProse() {
        let report = GoalCompletionReportLogic.parse(
            "Here is the verdict: {\"items\":[{\"title\":\"A\",\"done\":true,\"quality\":99}]} done")
        #expect(report?.items.first?.quality == 99)
    }

    @Test("garbage and empty items give nil")
    func parseGarbage() {
        #expect(GoalCompletionReportLogic.parse("looks fine to me") == nil)
        #expect(GoalCompletionReportLogic.parse(#"{"items":[]}"#) == nil)
        #expect(GoalCompletionReportLogic.parse(#"{"other":1}"#) == nil)
    }

    // MARK: - Evaluation

    @Test("all items above 95 and done is acceptable")
    func allAcceptable() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B")],
            report: GoalCompletionReport(items: [
                quality("A", score: 96), quality("B", score: 100),
            ]))
        #expect(evaluation.allAcceptable)
        #expect(evaluation.reworkTitles.isEmpty)
    }

    @Test("exactly 95 is NOT acceptable, 96 is")
    func thresholdStrict() {
        let at95 = GoalCompletionReportLogic.evaluate(
            plan: [item("A")],
            report: GoalCompletionReport(items: [quality("A", score: 95)]))
        #expect(!at95.allAcceptable)
        #expect(at95.reworkTitles == ["A"])

        let at96 = GoalCompletionReportLogic.evaluate(
            plan: [item("A")],
            report: GoalCompletionReport(items: [quality("A", score: 96)]))
        #expect(at96.allAcceptable)
    }

    @Test("not-done and unassessed items need rework")
    func deficient() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B"), item("C")],
            report: GoalCompletionReport(items: [
                quality("A", done: false, score: 100),
                quality("C", score: 97),
            ]))
        #expect(!evaluation.allAcceptable)
        #expect(evaluation.reworkTitles == ["A", "B"])
        #expect(evaluation.rows[1].quality == nil)
    }

    @Test("blocked items are reported but never reopened and do not block acceptance")
    func blockedExcluded() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B", .blocked)],
            report: GoalCompletionReport(items: [quality("A", score: 99)]))
        #expect(evaluation.allAcceptable)
        #expect(evaluation.reworkTitles.isEmpty)
        #expect(evaluation.rows[1].blocked)
    }

    @Test("a plan of only blocked items is NOT acceptable (F-GO-6)")
    func allBlockedNotAcceptable() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A", .blocked)],
            report: GoalCompletionReport(items: [quality("A", score: 99)]))
        #expect(!evaluation.allAcceptable)
    }

    @Test("done parent with a pending subtask is not acceptable (F-GO-6)")
    func pendingSubtaskBlocksAcceptance() {
        let parent = UserGoal.PlanItem(
            title: "A", status: .done,
            subtasks: [UserGoal.PlanItem(title: "sub", status: .todo)])
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [parent],
            report: GoalCompletionReport(items: [quality("A", score: 99)]))
        #expect(!evaluation.allAcceptable)
        #expect(evaluation.reworkTitles == ["A"])
    }

    // MARK: - Applying notes to a reproduced plan (F-GO-4)

    @Test("applying notes preserves concurrently added items")
    func applyingNotesPreservesConcurrentItems() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B")],
            report: GoalCompletionReport(items: [
                quality("A", score: 99), quality("B", score: 50),
            ]))
        // Пока работала оценка, план изменился: B снова in_progress, добавлен C.
        let current: [UserGoal.PlanItem] = [
            item("A"),
            UserGoal.PlanItem(title: "B", status: .inProgress),
            item("C", .todo),
        ]
        let updated = GoalCompletionReportLogic.applyingNotes(
            to: current, rows: evaluation.rows, reopenDeficient: true)
        #expect(updated.count == 3)
        #expect(updated[2].title == "C")
        #expect(updated[2].status == .todo)
        #expect(updated[2].note == nil)
        #expect(updated[0].note?.contains("99") == true)
        #expect(updated[1].status == .todo)
        #expect(updated[1].note != nil)
    }

    @Test("applying notes skips rows whose title vanished from the plan")
    func applyingNotesSkipsMissingTitles() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A")],
            report: GoalCompletionReport(items: [quality("A", score: 99)]))
        let updated = GoalCompletionReportLogic.applyingNotes(
            to: [item("Z", .todo)], rows: evaluation.rows, reopenDeficient: true)
        #expect(updated.map(\.title) == ["Z"])
        #expect(updated[0].note == nil)
    }

    @Test("completion notes are applied through GoalStore.mutate on a fresh plan (F-GO-4)")
    func applyNotesUsesMutate() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+GoalCompletion.swift")
        #expect(source.contains("GoalStore.mutate"))
        #expect(source.contains("applyingNotes("))
    }

    @Test("duplicate titles consume report items in order")
    func duplicateTitles() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("Same"), item("Same")],
            report: GoalCompletionReport(items: [
                quality("Same", score: 50), quality("Same", score: 99),
            ]))
        #expect(evaluation.rows.map(\.quality) == [50, 99])
        #expect(evaluation.reworkTitles == ["Same"])
    }

    // MARK: - Formatting

    @Test("the report announces completion and lists every item")
    func formatReport() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B"), item("C", .blocked)],
            report: GoalCompletionReport(items: [
                quality("A", score: 98),
                quality("B", score: 70, defects: ["нет тестов"]),
            ]))
        let text = GoalCompletionReportLogic.formatReport(
            goalTitle: "Goal", evaluation: evaluation, exhausted: false)
        #expect(text.contains("Оркестратор считает работу оконченной"))
        #expect(text.contains("✅ A — 98/100"))
        #expect(text.contains("❌ B — 70/100: нет тестов"))
        #expect(text.contains("⏸ C — заблокировано"))
        #expect(text.contains("отправляю на исправление"))
    }

    @Test("exhausted attempts are stated honestly")
    func formatExhausted() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A")],
            report: GoalCompletionReport(items: [quality("A", score: 10)]))
        let text = GoalCompletionReportLogic.formatReport(
            goalTitle: "Goal", evaluation: evaluation, exhausted: true)
        #expect(text.contains("лимит попыток"))
        #expect(text.contains("поставлена на паузу"))
    }

    @Test("the rework prompt lists deficient items with defects")
    func reworkPrompt() {
        let evaluation = GoalCompletionReportLogic.evaluate(
            plan: [item("A"), item("B")],
            report: GoalCompletionReport(items: [
                quality("A", done: false, score: 30, defects: ["не работает"]),
                quality("B", score: 99),
            ]))
        let prompt = GoalCompletionReportLogic.reworkPrompt(evaluation: evaluation)
        #expect(prompt.contains("A (30/100): не работает"))
        #expect(!prompt.contains("- B"))
    }

    // MARK: - Attempts

    @Test("attempts increment, peek and reset per goal")
    func attempts() {
        let store = GoalCompletionAttemptStore()
        let id = UUID()
        #expect(store.peek(id) == 0)
        #expect(store.increment(id) == 1)
        #expect(store.increment(id) == 2)
        #expect(store.peek(id) == 2)
        store.reset(id)
        #expect(store.peek(id) == 0)
    }
}
