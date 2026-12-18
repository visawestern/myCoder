import Foundation

import MyCoderCore
import MyCoderStorage
/// Compact wave progress for the goal panel: how much of the plan is done
/// and which wave runs next.
package struct GoalWaveProgress: Equatable {
    package let done: Int
    package let total: Int
    /// 1-based index of the next wave (0 when nothing is left).
    package let waveIndex: Int
    package let waveCount: Int
    package let nextStepTitle: String?

    package init(done: Int, total: Int, waveIndex: Int, waveCount: Int, nextStepTitle: String? = nil) {
        self.done = done
        self.total = total
        self.waveIndex = waveIndex
        self.waveCount = waveCount
        self.nextStepTitle = nextStepTitle
    }
}

package enum GoalProgressPresentationLogic {

    ///   waves; the first eligible step of the first wave is "next".
    /// - Input: the goal plan and the wave size.
    /// - Output: progress, or nil for an empty plan.
    /// - What: counts done steps and asks `GoalWaveLogic` for the remaining
    /// - Dependencies: GoalWaveLogic
    package static func progress(plan: [UserGoal.PlanItem],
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
