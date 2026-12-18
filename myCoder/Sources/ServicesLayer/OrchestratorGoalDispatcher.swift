import Foundation
import Combine

import MyCoderCore
import MyCoderStorage
/// Drives a goal plan in waves: each eligible plan step is analysed and
/// verified, then the plan is updated with the verdict.
///
/// The step runner is injected: production wires it to read-only sub-agents
/// (`SubagentRunner`), tests script it. The loop is bounded, so it always
/// terminates even when a step keeps failing.
@MainActor
package final class OrchestratorGoalDispatcher: ObservableObject {

    package init() {}
    package static let shared = OrchestratorGoalDispatcher()

    package struct Outcome: Equatable {
        package let verified: Bool
        package let summary: String

        package init(verified: Bool, summary: String) {
            self.verified = verified
            self.summary = summary
        }

    }

    /// Runs one plan step and returns its verified outcome.
    package var runStep: ((UserGoal, UserGoal.PlanItem) async -> Outcome)?

    private var isRunning = false
    private var cancelRequested = false

    /// Ask the current cycle to stop after the step in flight.
    /// - Input: none
    /// - Output: none
    /// - What: asks the running cycle to stop after the current step
    /// - Dependencies: cancelRequested
    package func cancel() {
        cancelRequested = true
    }

    ///   `maxStepsPerCycle` steps; a wave updates the plan atomically via
    ///   `GoalStore.mutate`; a wave where every step failed ends the cycle to
    ///   avoid spinning; a second concurrent call is a no-op.
    /// - Input: goal id, the goal store home, and the caps.
    /// - Output: how many waves were processed.
    /// - What: processes at most `maxWavesPerCycle` waves and
    /// - Dependencies: GoalWaveLogic, GoalStore, runStep, GoalDispatchLimits
    @discardableResult
    package func runNextWave(goalID: UUID,
                     homeDirectory: URL,
                     fileManager: FileManager = .default,
                     maxWavesPerCycle: Int = GoalDispatchLimits.maxWavesPerCycle,
                     maxStepsPerCycle: Int = GoalDispatchLimits.maxStepsPerCycle) async -> Int {
        guard !isRunning, let runStep else { return 0 }
        isRunning = true
        cancelRequested = false
        defer { isRunning = false }

        var processed = 0
        var processedSteps = 0
        for _ in 0..<maxWavesPerCycle {
            if cancelRequested || processedSteps >= maxStepsPerCycle { return processed }
            guard let goal = GoalStore.load(homeDirectory: homeDirectory, fileManager: fileManager)
                .first(where: { $0.id == goalID }) else { return processed }
            guard let wave = GoalWaveLogic.waves(for: goal.plan).first else { return processed }

            var outcomes: [(GoalWaveItem, Outcome)] = []
            for waveItem in wave.items {
                if cancelRequested || processedSteps >= maxStepsPerCycle { break }
                processedSteps += 1
                outcomes.append((waveItem, await runStep(goal, waveItem.item)))
            }
            guard !outcomes.isEmpty else { return processed }

            // Применяем по заголовку к СВЕЖЕМУ плану (F-GO-3): снимок волны
            // (planIndex) устаревает за время ходов — план могли перекомпоновать
            // (todo-sync) или шаг заблокировал пользователь. Заголовок — ключ,
            // дубли потребляются по порядку; done/blocked не перезаписываем.
            _ = try? GoalStore.mutate(id: goalID, homeDirectory: homeDirectory, fileManager: fileManager) { stored in
                var used = Set<Int>()
                for (waveItem, outcome) in outcomes {
                    let key = waveItem.item.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let index = stored.plan.indices.first(where: { candidate in
                        !used.contains(candidate)
                            && stored.plan[candidate].title.trimmingCharacters(in: .whitespacesAndNewlines) == key
                    }) else { continue }
                    used.insert(index)
                    let status = stored.plan[index].status
                    guard status != .done, status != .blocked else { continue }
                    stored.plan[index].status = outcome.verified ? .done : .todo
                    stored.plan[index].note = outcome.summary
                }
            }
            processed += 1
            if outcomes.allSatisfy({ !$0.1.verified }) { return processed }
        }
        return processed
    }
}
