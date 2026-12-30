import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

/// Synthetic only: real reviewer prompt/runner and exact captured data; the
/// completion closure replaces the provider, never reads settings or calls API.
@MainActor
@Suite("Task guidance quality review contract")
struct TaskGuidanceQualityReviewCaptureTests {
    private let owner = TaskGuidanceProfileSelection.ContinuationOwner(
        sceneID: UUID(), sceneVisit: UUID(), feedVisit: UUID(), databaseVisit: UUID(),
        sessionID: Data("synthetic-review-chat".utf8), projectRoot: nil, taskID: UUID())

    private let verdict = """
    {"score":100,"findings":["Synthetic answer"],"missing":[],"requiresUser":false,"reason":"Accepted"}
    """

    private func item(_ criterion: String) -> PlanTodoItem {
        PlanTodoItem(id: "T1", title: "Synthetic", status: "running", todoStatus: "in_progress",
                     dependsOn: [], acceptanceCriteria: [criterion], isActive: true)
    }

    private func capture(prompt: String = "Let's talk about this", mode: AgentMode = .build,
                         profile: TaskGuidanceProfile = .conversation, answer: String = "Answer",
                         evidence: String = "Observed fact", acceptance: [String] = [],
                         planItems: [PlanTodoItem] = [],
                         stage: TaskGuidanceStageContext = .init()) throws -> TaskGuidanceQualityReviewCapture {
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: prompt, mode: mode,
            taskOwner: owner, context: stage, explicitChoice: profile)
        return try #require(TaskGuidanceQualityReviewCapture(plan: plan, currentOwner: owner, currentMode: mode,
            currentStage: stage, latestHumanPrompt: prompt, request: "Earlier context\nLatest: " + prompt,
            answer: answer, toolEvidence: evidence, acceptance: acceptance, alreadyDone: "", planItems: planItems))
    }

    @Test("English reviewer system is stable across human request languages without changing raw authored/evidence bytes",
          arguments: ["Let's talk", "Давай поговорим", "มาคุยกัน"])
    func englishReviewerAcrossLanguages(_ prompt: String) async throws {
        let bound = try capture(prompt: prompt, answer: "Ответ • คำตอบ", evidence: "fixture -> OK")
        var observed: [DirectChatMessage] = []
        let outcome = await AnswerQualityGateRunner.evaluateCaptured(capture: bound, planItems: [],
            current: { bound }, noStopOrdered: false, reviewWithoutPlan: true, complete: { messages in
                observed = messages
                return self.verdict
            })
        #expect(outcome?.verdict?.score == 100)
        try #require(observed.count == 2)
        let system = observed[0].content
        #expect(observed[0].role == "system")
        #expect(system.contains(TaskGuidanceProfileSelection.responseLanguageInvariant))
        #expect(system.contains("Captured review profile: conversation. Captured host mode: Build."))
        #expect(system.contains("Do not demand code, a plan, repository inspection or tests"))
        #expect(!system.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) })
        #expect(!system.contains("synthetic-review-chat"))
        let reference = try capture(prompt: "Let's talk")
        let referenceMessages = AnswerQualityGate.verdictPrompt(request: reference.request, answer: reference.answer,
            planText: "", toolEvidence: reference.toolEvidence, reviewCapture: reference)
        #expect(Data(system.utf8) == Data(referenceMessages[0].content.utf8))
        #expect(observed[1].content.contains(prompt))
        #expect(observed[1].content.contains("Ответ • คำตอบ"))
        #expect(observed[1].content.contains("fixture -> OK"))
    }

    @Test("Actual runtime UI locale changes do not change reviewer system or latest Thai task")
    func actualUISelectionDoesNotChangeModelLanguageContract() throws {
        let bound = try capture(prompt: "มาคุยกัน")
        let previous = LocalizationRuntime.currentLanguage
        defer { LocalizationRuntime.currentLanguage = previous }
        LocalizationRuntime.currentLanguage = .english
        let baseline = AnswerQualityGate.verdictPrompt(request: bound.request, answer: bound.answer,
            planText: "", toolEvidence: bound.toolEvidence, reviewCapture: bound)
        // This is synchronous on MainActor; no suspension while the fixture changes process locale.
        for locale in [.russian, .japanese, .english] as [AppLanguage] {
            LocalizationRuntime.currentLanguage = locale
            let result = AnswerQualityGate.verdictPrompt(request: bound.request, answer: bound.answer,
                planText: "", toolEvidence: bound.toolEvidence, reviewCapture: bound)
            #expect(Data(result[0].content.utf8) == Data(baseline[0].content.utf8))
            #expect(Data(result[1].content.utf8) == Data(baseline[1].content.utf8))
            #expect(result[1].content.contains("มาคุยกัน"))
        }
    }

    @Test("A profile or mode is never promoted from a changed plan or latest human bytes")
    func exactCapturedModeAndProfile() throws {
        let request = "Implement API é"
        let stage = TaskGuidanceStageContext(scope: .existingChange, stage: .implementAtom)
        let plan = TaskGuidanceCardPlan.prepare(latestHumanPrompt: request, mode: .build, taskOwner: owner,
            context: stage, explicitChoice: .implementation)
        #expect(TaskGuidanceQualityReviewCapture(plan: plan, currentOwner: owner, currentMode: .plan,
            currentStage: stage, latestHumanPrompt: request, request: request, answer: "x", toolEvidence: "",
            acceptance: [], alreadyDone: "", planItems: []) == nil)
        #expect(TaskGuidanceQualityReviewCapture(plan: plan, currentOwner: owner, currentMode: .build,
            currentStage: .init(), latestHumanPrompt: request, request: request, answer: "x", toolEvidence: "",
            acceptance: [], alreadyDone: "", planItems: []) == nil)
        #expect(TaskGuidanceQualityReviewCapture(plan: plan, currentOwner: owner, currentMode: .build,
            currentStage: stage, latestHumanPrompt: "Implement API e\u{301}", request: request, answer: "x", toolEvidence: "",
            acceptance: [], alreadyDone: "", planItems: []) == nil)
        let design = try capture(prompt: "Design the software architecture for a Swift API", mode: .plan, profile: .projectArchitecture,
                                 stage: .init(scope: .newProduct, stage: .dataContract))
        let implementation = try capture(prompt: "Implement a Swift API", mode: .build, profile: .implementation,
                                         stage: stage)
        #expect(design.reviewScopeInstruction.contains("Captured host mode: Plan"))
        #expect(design.reviewScopeInstruction.contains("Do not demand implementation"))
        #expect(implementation.reviewScopeInstruction.contains("Build mode is not authorization"))
        #expect(implementation.reviewScopeInstruction.contains("required verification only where in scope"))
        #expect(design != implementation)
    }

    @Test("Changed answer, criteria, full plan or profile refuses old review before any completion")
    func staleBeforeDispatch() async throws {
        let plan = [item("Original criterion")]
        let first = try capture(prompt: "Brainstorm layout ideas", profile: .brainstorm, acceptance: ["One"], planItems: plan)
        let changed = [
            try capture(prompt: "Brainstorm layout ideas", profile: .brainstorm, answer: "Changed", acceptance: ["One"], planItems: plan),
            try capture(prompt: "Brainstorm layout ideas", profile: .brainstorm, acceptance: ["Two"], planItems: plan),
            try capture(prompt: "Brainstorm layout ideas", profile: .brainstorm, acceptance: ["One"], planItems: [item("Different criterion")]),
            try capture(prompt: "Brainstorm layout ideas", profile: .conversation, acceptance: ["One"], planItems: plan)
        ]
        for candidate in changed {
            var calls = 0
            let result = await AnswerQualityGateRunner.evaluateCaptured(capture: first, planItems: plan,
                current: { candidate }, noStopOrdered: true, complete: { _ in
                    calls += 1; return self.verdict
                })
            #expect(result == nil && calls == 0)
        }
    }

    @Test("An owner observation lost during completion cannot revive a stale quality result after ABA")
    func staleDuringCompletionCannotContinue() async throws {
        let first = try capture(acceptance: ["Criterion"])
        let changed = try capture(evidence: "New evidence", acceptance: ["Criterion"])
        var checks = 0, calls = 0
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: first, planItems: [],
            current: {
                checks += 1
                return checks == 3 ? changed : first
            }, noStopOrdered: true, reviewWithoutPlan: true, retries: .init(sleep: { _ in
                Issue.record("Stale review must not retry")
            }), complete: { _ in
                calls += 1
                return """
                {"score":10,"findings":[],"missing":["unrelated task"],"requiresUser":false,"reason":"Synthetic stale"}
                """
            })
        #expect(calls == 1 && result == nil)
        #expect(checks == 3)
    }

    @Test("Cancellation during any exact current-owner await suppresses dispatch or verdict",
          arguments: [1, 2, 3, 4])
    func cancellationDuringOwnerObservation(_ cancelAt: Int) async throws {
        let bound = try capture()
        let result = await Task { @MainActor in
            var checks = 0
            var calls = 0
            let outcome = await AnswerQualityGateRunner.evaluateCaptured(capture: bound, planItems: [],
                current: {
                    checks += 1
                    if checks == cancelAt { withUnsafeCurrentTask { $0?.cancel() } }
                    await Task.yield()
                    return bound
                }, noStopOrdered: true, reviewWithoutPlan: true, complete: { _ in
                    calls += 1
                    return self.verdict
                })
            return (outcome == nil, calls, checks)
        }.value
        #expect(result.0)
        #expect(result.1 == (cancelAt <= 2 ? 0 : 1))
        #expect(result.2 == cancelAt)
    }

    @Test("Noncoding low-score continuation is typed host feedback, not legacy user text")
    func typedNoncodingFeedback() async throws {
        let bound = try capture(prompt: "มาคุยกัน", mode: .plan)
        let result = await AnswerQualityGateRunner.evaluateCaptured(capture: bound, planItems: [],
            current: { bound }, noStopOrdered: true, reviewWithoutPlan: true, complete: { _ in
                """
                {"score":50,"findings":[],"missing":["ขอคำอธิบายเพิ่ม"],"requiresUser":false,"reason":"Needs clarity"}
                """
            })
        let outcome = try #require(result)
        guard case .hostReviewContinuation(let feedback) = outcome.decision else {
            Issue.record("Captured low score must not become a legacy human continuation")
            return
        }
        #expect(feedback.origin == .automaticAssessment)
        #expect(feedback.receipt == bound.receipt)
        #expect(feedback.content.contains("not a human request"))
        #expect(feedback.content.contains("Captured review profile: conversation. Captured host mode: Plan."))
        #expect(feedback.content.contains("Do not demand code, a plan, repository inspection or tests"))
        #expect(feedback.content.contains("The reviewer cannot authorize tools"))
        #expect(feedback.content.contains("ขอคำอธิบายเพิ่ม"))
        #expect(!feedback.content.contains(AnswerQualityGate.feedbackPrefix))
        #expect(!AnswerQualityGate.isAutomaticContinuation(feedback.content))
        let parsed = try #require(outcome.verdict)
        #expect(AnswerQualityGate.note(for: parsed, decision: outcome.decision).contains("not dispatched"))
        let legacy = AnswerQualityGate.decision(verdict: parsed, planComplete: false,
            noStopOrdered: true)
        guard case .continueTurn(let text) = legacy else {
            Issue.record("Uncaptured legacy continuation changed")
            return
        }
        #expect(text.hasPrefix(AnswerQualityGate.feedbackPrefix))
    }

}
