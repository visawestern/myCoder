import Foundation

import MyCoderCore
import MyCoderStorage
package enum ExecutionStepSyncLogic {
    /// - Input: части сообщения и существующие шаги.
    /// - Output: шаги задачи, обновлённые по частям.
    /// - What: проходит части и синхронизирует статусы/заголовки шагов.
    /// - Dependencies: `TaskStep`, `titleForStep`.
    package static func steps(from parts: [MessagePartContent], existing: [TaskStep] = []) -> [TaskStep] {
        var steps: [TaskStep] = []
        var stepIndex = 0

        for part in parts {
            switch part {
            case .stepStart:
                stepIndex += 1
                let title = titleForStep(number: stepIndex, existing: existing)
                steps.append(TaskStep(title: title, status: .inProgress))
            case .stepFinish:
                if var last = steps.popLast() {
                    last.status = .completed
                    steps.append(last)
                }
            default:
                break
            }
        }

        return steps
    }

    /// - Input: старые и новые шаги.
    /// - Output: incoming, если он непуст, иначе existing.
    /// - What: новые шаги полностью заменяют старые.
    /// - Dependencies: нет.
    package static func mergedSteps(existing: [TaskStep], incoming: [TaskStep]) -> [TaskStep] {
        guard !incoming.isEmpty else { return existing }
        return incoming
    }

    /// - Input: номер шага и существующие шаги.
    /// - Output: сохранённый заголовок или `Step N`.
    /// - What: переносит имя шага по индексу.
    /// - Dependencies: `TaskStep`.
    private static func titleForStep(number: Int, existing: [TaskStep]) -> String {
        let index = number - 1
        guard existing.indices.contains(index) else { return "Step \(number)" }
        return existing[index].title
    }
}
