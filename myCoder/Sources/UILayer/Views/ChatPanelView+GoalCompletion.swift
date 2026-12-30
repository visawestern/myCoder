import Foundation
import MyCoderCore
import MyCoderServices

/// Completion gate in orchestrator mode: when the devil's-advocate verdict
/// says the goal is done, the orchestrator still scores every plan item.
/// Below the threshold the deficient items are reopened and sent back to the
/// model; the loop is bounded by `GoalCompletionAttemptStore`.
extension ChatPanelView {

    /// - Input: the goal the host is about to finish, and its chat.
    /// - Output: true when finishing may proceed; false when the goal was
    ///   sent back for rework (or paused after exhausted attempts).
    /// - What: in orchestrator mode only — fresh goal from the store, last
    ///   finished answer as evidence, per-item assessment, report message,
    ///   reopen deficient items with defects in notes, continuation prompt.
    ///   Честные пропуски без вызова оценщика (нет плана, нет ответа) идут
    ///   дальше; недоступность оценки — пауза с причиной, а не «выполнено»
    ///   вслепую (F-GO-5).
    /// - Dependencies: `GoalCompletionAssessor`, `GoalCompletionReportLogic`,
    ///   `GoalStore`, `TurnToolEvidence`.
    @MainActor func assessGoalCompletionBeforeFinish(goal: UserGoal, sessionID: String?,
        owner: LegacyGoalReviewOwner, lifetime: LegacyQualityReviewLifetime) async -> Bool {
        guard lifetime.check() else { return false }
        guard ContextModeLogic.runsDevilsAdvocate(owner.contextMode.effectiveMode) else { return true }
        let home = owner.registryHomeDirectory
        guard let fresh = GoalStore.load(homeDirectory: home).first(where: { $0.id == goal.id }),
              !fresh.plan.isEmpty else { return true }
        let assessor = GoalCompletionAssessor(complete: { system, user in
            try await completeLegacyGoalReview([DirectChatMessage(role: "system", content: system),
                DirectChatMessage(role: "user", content: user)], lifetime: lifetime, rounds: 1)
        })
        let report = await assessor.assess(goal: fresh, lastAssistantText: owner.answer, toolEvidence: owner.toolEvidence,
            language: appState.appLanguage,
            retries: reviewRetries(sessionID: sessionID, turn: owner.terminal.turn, isCurrent: { lifetime.check() }))
        guard lifetime.check() else { return false }
        clearReviewStatus(sessionID: sessionID)
        guard lifetime.check(), GoalStore.load(homeDirectory: home).first(where: { $0.id == fresh.id }) == fresh
        else { return false }
        guard let report else {
            // Оценщик не ответил или ответ не разобран: НЕ закрываем цель как
            // выполненную без оценки (F-GO-5) — пауза с честной причиной
            // в сторе И в чате (пользователю, не модели).
            guard (try? GoalStore.settleActive(id: fresh.id, reason: GoalCompletionReportLogic.assessmentUnavailableText(),
                                                homeDirectory: home)) == true else { return false }
            announceCompletion(sessionID: fresh.chatID ?? sessionID, terminalID: fresh.id)
            let note = GoalCompletionReportLogic.assessmentPausedNote()
            if let sessionID { appState.environment.console.store.log(sessionID: sessionID, note) }
            await postCompletionReport(note, sessionID: sessionID)
            GoalService.notifyChanged()
            projectGoalPlanToChat(goalID: fresh.id, home: home)
            return false
        }

        let evaluation = GoalCompletionReportLogic.evaluate(plan: fresh.plan, report: report)

        if evaluation.allAcceptable {
            appState.environment.goalCompletionAttempts.reset(fresh.id)
            await postCompletionReport(
                GoalCompletionReportLogic.formatReport(
                    goalTitle: fresh.title, evaluation: evaluation, exhausted: false),
                sessionID: sessionID)
            return true
        }

        let attempt = appState.environment.goalCompletionAttempts.increment(fresh.id)
        let exhausted = attempt > GoalCompletionReportLogic.maxAttempts
        await postCompletionReport(
            GoalCompletionReportLogic.formatReport(
                goalTitle: fresh.title, evaluation: evaluation, exhausted: exhausted),
            sessionID: sessionID)

        guard lifetime.check() else { return false }
        applyCompletionNotes(evaluation: evaluation, goal: fresh, home: home,
                             reopenDeficient: !exhausted)
        GoalService.notifyChanged()
        projectGoalPlanToChat(goalID: fresh.id, home: home)

        if exhausted {
            guard lifetime.check(), (try? GoalStore.settleActive(id: fresh.id, reason: GoalCompletionReportLogic.exhaustedErrorText(),
                                                homeDirectory: home)) == true else { return false }
            announceCompletion(sessionID: fresh.chatID ?? sessionID, terminalID: fresh.id)
            GoalService.notifyChanged()
            projectGoalPlanToChat(goalID: fresh.id, home: home)
            return false
        }

        guard lifetime.check() else { return false }
        await sendDirectly(
            text: GoalCompletionReportLogic.reworkPrompt(evaluation: evaluation),
            files: [],
            agentModeOverride: nil,
            sessionID: sessionID,
            goalVerifyDepth: 0, capturedPredecessor: owner.predecessor, predecessorWasCaptured: true
        )
        return false
    }

    /// - Input: evaluation, goal, store home, reopen flag.
    /// - Output: none.
    /// - What: writes quality notes into plan items; deficient non-blocked
    ///   items go back to todo when reopening, acceptable items keep their
    ///   status and gain a quality note when they have none.
    /// - Dependencies: `GoalStore.updatePlan`, `GoalCompletionReportLogic.note`.
    package func applyCompletionNotes(evaluation: GoalCompletionEvaluation,
                              goal: UserGoal,
                              home: URL,
                              reopenDeficient: Bool) {
        // Применяем к СВЕЖЕМУ плану внутри мутации стора (F-GO-4): снимок
        // `goal` из момента старта оценки мог устареть за время вызова
        // модели, и updatePlan целиком затирал конкурентные записи.
        _ = try? GoalStore.mutate(id: goal.id, homeDirectory: home) { current in
            current.plan = GoalCompletionReportLogic.applyingNotes(
                to: current.plan, rows: evaluation.rows, reopenDeficient: reopenDeficient)
        }
    }

    /// - Input: report text, chat id.
    /// - Output: none.
    /// - What: appends the report as a persisted system message.
    /// - Dependencies: `messageStore`, `Message`.
    package func postCompletionReport(_ text: String, sessionID: String?) async {
        guard let sessionID, !sessionID.isEmpty else { return }
        await MainActor.run {
            messageStore.append(
                Message(id: UUID().uuidString, role: .system, content: text, isStreaming: false),
                to: sessionID)
        }
    }
}
