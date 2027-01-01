import Foundation
import MyCoderStorage

/// Goal checkpoint waves and independent goal-step review.
extension ChatPanelView {
    // MARK: - Goal waves (Stage 4)

    /// Home of the goal store, same as the goal panel uses.
    private var goalStoreHome: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    /// The active goal scoped to this chat/project, if any.
    /// - Input: none
    /// - Output: goal or nil
    /// - What: active goal scoped to this chat
    /// - Dependencies: GoalStore, GoalContextLogic
    package func currentActiveGoal() -> UserGoal? {
        let context = GoalContextLogic.context(
            chatID: appState.selectedSession?.id,
            sessionDirectory: appState.selectedSession?.directory,
            selectedWorkspacePath: appState.selectedWorkspace?.path
        )
        let goals = GoalStore.load(homeDirectory: goalStoreHome)
        guard let goal = GoalContextLogic.target(in: goals, context: context),
              goal.state == .active else { return nil }
        return goal
    }

    /// At a checkpoint in orchestrator mode, works the next wave of the
    /// active goal's plan: each step is analysed and verified read-only, then
    /// the plan is updated. A no-op outside orchestrator mode or without a
    /// scoped active goal.
    /// - Input: none
    /// - Output: none
    /// - What: orchestrator-only wave dispatch at a checkpoint
    /// - Dependencies: OrchestratorGoalDispatcher, currentActiveGoal
    package func runOrchestratorGoalWaveIfNeeded() {
        guard appState.effectiveContextMode == .orchestrator,
              !appState.isLoading,
              let goal = currentActiveGoal() else { return }
        let home = goalStoreHome
        let dispatcher = appState.environment.goalDispatcher
        dispatcher.runStep = { [self] goal, waveItem in
            await assessGoalStep(goal: goal, item: waveItem)
        }
        Task {
            await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
            dispatcher.runStep = nil
            // The plan changed on disk: refresh the goal panel.
            GoalService.notifyChanged()
        }
    }

    /// Analyses one plan step with a read-only sub-agent, then verifies the
    /// claim with a second one. `done` requires both signals.
    /// - Input: goal, item
    /// - Output: verified outcome
    /// - What: read-only analysis plus independent verification
    /// - Dependencies: subagentLauncher, GoalStepVerificationLogic
    package func assessGoalStep(goal: UserGoal,
                        item: UserGoal.PlanItem) async -> OrchestratorGoalDispatcher.Outcome {
        let launcher = subagentLauncher(
            projectRoot: appState.selectedWorkspace?.path ?? "",
            transport: expectedTaskTransport(),
            sessionID: appState.selectedSession?.id
        )
        let workerText = await launcher(
            "Plan step: \(item.title)",
            GoalStepVerificationLogic.workerPrompt(goalTitle: goal.title, stepTitle: item.title)
        )
        let verifierText = await launcher(
            "Verify: \(item.title)",
            GoalStepVerificationLogic.verifierPrompt(
                goalTitle: goal.title, stepTitle: item.title, workerReport: workerText)
        )
        switch GoalStepVerificationLogic.decision(
            workerText: workerText, verifierText: verifierText) {
        case .stepDone(let note):
            return .init(verified: true, summary: note)
        case .keepOpen(let note):
            return .init(verified: false, summary: note)
        }
    }
}
