import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

@Suite("Goal completion assessor")
struct GoalCompletionAssessorTests {

    private func goal() -> UserGoal {
        UserGoal(title: "Ship feature", plan: [
            UserGoal.PlanItem(title: "Parser", status: .done),
            UserGoal.PlanItem(title: "Tests", status: .done),
        ])
    }

    @Test("a scored JSON answer becomes the report")
    func scoredAnswer() async {
        let assessor = GoalCompletionAssessor { _, _ in
            #"{"items":[{"title":"Parser","done":true,"quality":97,"defects":[]},{"title":"Tests","done":true,"quality":80,"defects":["нет краевых тестов"]}]}"#
        }
        let report = await assessor.assess(
            goal: goal(), lastAssistantText: "done", toolEvidence: "write_file OK",
            language: .english)
        #expect(report?.items.map(\.quality) == [97, 80])
        #expect(report?.items[1].defects == ["нет краевых тестов"])
    }

    @Test("cancelling the wait after a provider failure yields no invented report")
    func modelFailure() async {
        let assessor = GoalCompletionAssessor { _, _ in
            throw NSError(domain: "test", code: 1)
        }
        let report = await assessor.assess(
            goal: goal(), lastAssistantText: "done", toolEvidence: "",
            language: .english,
            retries: InternalReviewRetries(sleep: { _ in throw CancellationError() }))
        #expect(report == nil)
    }

    @Test("garbage yields nil")
    func garbage() async {
        let assessor = GoalCompletionAssessor { _, _ in "looks good, ship it" }
        let report = await assessor.assess(
            goal: goal(), lastAssistantText: "done", toolEvidence: "",
            language: .russian)
        #expect(report == nil)
    }

    @Test("the prompt demands per-item scored JSON and carries the plan")
    func promptShape() {
        let messages = GoalCompletionAssessor.promptMessages(
            goal: goal(), lastAssistantText: "answer", toolEvidence: "write_file OK",
            language: .russian)
        #expect(messages.count == 2)
        #expect(messages[0].content.contains("адвокат дьявола"))
        #expect(messages[0].content.contains("\"quality\""))
        #expect(messages[1].content.contains("Parser"))
        #expect(messages[1].content.contains("write_file OK"))
    }

    @Test("huge last answer is bounded in the assessment prompt (F-GO-5)")
    func hugeAnswerBounded() {
        let huge = String(repeating: "x", count: 200_000)
        let messages = GoalCompletionAssessor.promptMessages(
            goal: goal(), lastAssistantText: huge, toolEvidence: "",
            language: .english)
        let user = messages.last?.content ?? ""
        #expect(user.count < 50_000, "user prompt chars=\(user.count)")
    }

    @Test("transient model failures are retried until a report parses (owner 2026-12-11)")
    func assessRetriesTransientFailures() async {
        let counter = CallCounter()
        let assessor = GoalCompletionAssessor { _, _ in
            await counter.bump()
            if await counter.value < 4 {
                throw NSError(domain: "test", code: 1)
            }
            return #"{"items":[{"title":"Parser","done":true,"quality":97,"defects":[]},{"title":"Tests","done":true,"quality":80,"defects":[]}]}"#
        }
        let report = await assessor.assess(
            goal: goal(), lastAssistantText: "done", toolEvidence: "",
            language: .english, retries: InternalReviewRetries(sleep: { _ in }))
        #expect(await counter.value == 4)
        #expect(report?.items.map(\.quality) == [97, 80])
    }

    @Test("ten unusable answers yield nil after exactly ten attempts")
    func assessExhaustsTenAttempts() async {
        var prompts: [String] = []
        let assessor = GoalCompletionAssessor { system, _ in
            prompts.append(system)
            return "not json at all"
        }
        let report = await assessor.assess(
            goal: goal(), lastAssistantText: "done", toolEvidence: "",
            language: .english)
        #expect(report == nil)
        #expect(prompts.count == 10)
        #expect(prompts.last != prompts.first)
        #expect(prompts.last?.contains("valid JSON") == true)
        #expect(Set(prompts.dropFirst()).count == 1)
    }

    @Test("the completion gate fails closed when assessment is unavailable (F-GO-5)")
    func gateFailsClosed() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+GoalCompletion.swift")
        let start = try #require(source.range(of: "guard let report else {"))
        let end = try #require(source.range(of: "let evaluation =", range: start.upperBound..<source.endIndex))
        let unavailable = source[start.upperBound..<end.lowerBound]
        #expect(unavailable.contains(
            "GoalStore.settleActive(id: fresh.id, reason: GoalCompletionReportLogic.assessmentUnavailableText()"))
        #expect(unavailable.contains("== true else { return false }"))
        #expect(!unavailable.contains("return true"))
        let statements = unavailable.split(separator: "\n").map {
            $0.trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
        #expect(Array(statements.suffix(2)) == ["return false", "}"])
    }

    @Test("an unavailable assessment persists a pause and blocks stale completion")
    func unavailableAssessmentPausesOnlyItsGoal() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("completion-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        var active = goal()
        active.state = .active
        var other = goal()
        other.state = .active
        try GoalStore.save([active, other], homeDirectory: home)

        let reason = GoalCompletionReportLogic.assessmentUnavailableText()
        #expect(try GoalStore.settleActive(id: active.id, reason: reason, homeDirectory: home))
        #expect(try !GoalStore.settleActive(id: active.id, reason: nil, homeDirectory: home))
        let reloaded = GoalStore.load(homeDirectory: home)
        let paused = try #require(reloaded.first { $0.id == active.id })
        #expect(paused.state == .paused)
        #expect(paused.lastError == reason)
        let neighbor = try #require(reloaded.first { $0.id == other.id })
        #expect(neighbor.state == .active)
        #expect(neighbor.lastError == nil)
    }
}
