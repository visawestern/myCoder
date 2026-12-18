import Foundation

import MyCoderCore
import MyCoderStorage
/// Deterministic judgment about a goal's plan. This is the host-side ground
/// truth the internal model's verdict is checked against: a plan is complete
/// only when every step is `done`; anything else is listed as not-done so the
/// continuation prompt can name exactly what remains.
package enum GoalPlanStatusLogic {

    /// A plan is "ready to run" when it has at least one concrete step. An
    /// empty plan means the model has not decomposed the goal yet — the host
    /// asks it to build the plan first.
    /// - Input: `plan` — [UserGoal.PlanItem]
    /// - Output: Bool
    /// - What: A plan is "ready to run" when it has at least one concrete step. An empty plan means the model has not decomposed the goal yet — the host asks it to build the plan first.
    /// - Dependencies: `UserGoal`, `PlanItem`
    package static func ready(_ plan: [UserGoal.PlanItem]) -> Bool {
        !plan.isEmpty
    }

    /// True when every step is done — including all substeps of every step:
    /// a done parent with pending substeps is not complete (2026-12-07).
    /// - Input: `plan` — [UserGoal.PlanItem]
    /// - Output: Bool
    /// - What: True when every step is done — including all substeps of every step: a done parent with pending substeps is not complete (2026-12-07).
    /// - Dependencies: `UserGoal`, `PlanItem`
    package static func isComplete(_ plan: [UserGoal.PlanItem]) -> Bool {
        !plan.isEmpty && plan.allSatisfy { item in
            item.status == .done && item.subtasks.allSatisfy { $0.status == .done }
        }
    }

    /// Hard cap on automatic goal-continue turns. After this many verification
    /// rounds the goal is not being closed by the model, we stop injecting
    /// continuation prompts to avoid an infinite loop.
    package static let maxAutoContinues = 5

    /// Titles of steps that are NOT done (including blocked/in-progress/todo,
    /// and done-looking parents whose substeps are still pending).
    /// - Input: `plan` — [UserGoal.PlanItem]
    /// - Output: [String]
    /// - What: Titles of steps that are NOT done (including blocked/in-progress/todo, and done-looking parents whose substeps are still pending).
    /// - Dependencies: `UserGoal`, `PlanItem`
    package static func notDoneItems(_ plan: [UserGoal.PlanItem]) -> [String] {
        plan.filter { item in
            item.status != .done || !item.subtasks.allSatisfy { $0.status == .done }
        }.map(\.title)
    }

    /// Short reason string used in the continuation prompt / status line.
    /// - Input: `plan` — [UserGoal.PlanItem]
    /// - Output: String
    /// - What: Short reason string used in the continuation prompt / status line.
    /// - Dependencies: `UserGoal`, `PlanItem`
    package static func notDoneReason(_ plan: [UserGoal.PlanItem]) -> String {
        let items = notDoneItems(plan)
        guard !items.isEmpty else { return "" }
        return items.joined(separator: "; ")
    }
}
