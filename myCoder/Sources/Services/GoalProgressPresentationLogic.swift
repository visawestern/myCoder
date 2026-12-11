import Foundation

/// Compact wave progress for the goal panel: how much of the plan is done
/// and which wave runs next.
struct GoalWaveProgress: Equatable {
    let done: Int
    let total: Int
    /// 1-based index of the next wave (0 when nothing is left).
    let waveIndex: Int
    let waveCount: Int
    let nextStepTitle: String?
}

enum GoalProgressPresentationLogic {

    ///   waves; the first eligible step of the first wave is "next".
    /// - Input: the goal plan and the wave size.
    /// - Output: progress, or nil for an empty plan.
    /// - What: counts done steps and asks `GoalWaveLogic` for the remaining
/// - Dependencies: GoalWaveLogic
    static func progress(plan: [UserGoal.PlanItem],
                         maxItemsPerWave: Int = GoalWaveLogic.defaultMaxItemsPerWave) -> GoalWaveProgress? {
        guard !plan.isEmpty else { return nil }
        let waves = GoalWaveLogic.waves(for: plan, maxItemsPerWave: maxItemsPerWave)
        return GoalWaveProgress(
            done: plan.filter { $0.status == .done }.count,
            total: plan.count,
            waveIndex: waves.isEmpty ? 0 : 1,
            waveCount: waves.count,
            nextStepTitle: waves.first?.items.first?.item.title
        )
    }
}
