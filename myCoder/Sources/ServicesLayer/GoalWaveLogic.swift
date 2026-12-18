import Foundation

import MyCoderCore
import MyCoderStorage
/// One eligible plan step with its position in the stored plan. The index is
/// carried separately so two steps with the same title can never update each
/// other.
package struct GoalWaveItem: Equatable {
    package let planIndex: Int
    package let item: UserGoal.PlanItem

    package init(planIndex: Int, item: UserGoal.PlanItem) {
        self.planIndex = planIndex
        self.item = item
    }

}

/// One batch of plan steps that may be worked on together.
package struct GoalWave: Equatable {
    package let index: Int
    package let items: [GoalWaveItem]

    package init(index: Int, items: [GoalWaveItem]) {
        self.index = index
        self.items = items
    }

}

/// Splits a goal plan into waves. Only steps that still need work are
/// included: done steps are skipped, blocked steps are left to the user,
/// todo and in-progress steps are eligible. The order is the plan order, so
/// the result is deterministic.
package enum GoalWaveLogic {

    package static let defaultMaxItemsPerWave = 5
    /// - Input: plan, limit
    /// - Output: waves of eligible items
    /// - What: skips done/blocked, chunks in order
    /// - Dependencies: GoalWaveItem, GoalWave
    package static func waves(for plan: [UserGoal.PlanItem],
                      maxItemsPerWave: Int = defaultMaxItemsPerWave) -> [GoalWave] {
        let limit = max(1, maxItemsPerWave)
        let eligible = plan.enumerated().compactMap { index, item -> GoalWaveItem? in
            guard item.status == .todo || item.status == .inProgress else { return nil }
            return GoalWaveItem(planIndex: index, item: item)
        }
        guard !eligible.isEmpty else { return [] }

        var result: [GoalWave] = []
        var waveIndex = 0
        var start = 0
        while start < eligible.count {
            let end = min(start + limit, eligible.count)
            result.append(GoalWave(index: waveIndex, items: Array(eligible[start..<end])))
            waveIndex += 1
            start = end
        }
        return result
    }

    ///   there is nothing to declare done).
    /// - Input: a plan.
    /// - Output: true when every step is done (an empty plan is not finished:
    /// - What: non-empty and every step done
    /// - Dependencies: none
    package static func isFinished(_ plan: [UserGoal.PlanItem]) -> Bool {
        !plan.isEmpty && plan.allSatisfy { $0.status == .done }
    }
}

/// Caps for one goal-dispatch cycle. A plain enum (not a @MainActor class)
/// so they can be default arguments without isolation warnings.
package enum GoalDispatchLimits {
    package static let maxWavesPerCycle = 3
    package static let maxStepsPerCycle = 12
}
