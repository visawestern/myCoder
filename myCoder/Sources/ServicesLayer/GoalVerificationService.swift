import Foundation

import MyCoderCore
import MyCoderStorage
/// Runs the automatic post-turn goal verification: after the model's answer is
/// complete, an internal model acts as devil's advocate and checks whether the
/// plan steps are REALLY done. When not complete, a continuation prompt
/// («продолжай по плану, обнови прогресс») is returned so the host can inject
/// it back into the chat.
package struct GoalVerificationService {
    package typealias Transport = (_ system: String, _ user: String) async throws -> String

    package var transport: Transport

    package init(transport: @escaping Transport) {
        self.transport = transport
    }

    package struct Outcome: Equatable, Sendable {
        package var verdict: GoalVerdict
        package var continuation: String?

        package init(verdict: GoalVerdict, continuation: String? = nil) {
            self.verdict = verdict
            self.continuation = continuation
        }
    }

    /// - Input: цель, последний ответ ассистента, язык.
    /// - Output: итог проверки достижения цели.
    /// - What: строит devil-advocate промпты, спрашивает модель и сводит вердикт.
    /// - Dependencies: `GoalVerificationPromptBuilder`, `GoalVerdict`, `transport`.
    package func verify(goal: UserGoal,
                lastAssistantText: String,
                language: AppLanguage) async -> Outcome {
        let system = GoalVerificationPromptBuilder.devilAdvocateSystem(language: language)
        let user = GoalVerificationPromptBuilder.verificationUser(
            goal: goal, lastAssistantText: lastAssistantText, language: language)

        var modelVerdict: GoalVerdict? = nil
        do {
            let answer = try await transport(system, user)
            modelVerdict = GoalVerdictParser.parse(answer)
        } catch {
            modelVerdict = nil
        }

        let verdict = GoalVerdictParser.merged(model: modelVerdict, plan: goal.plan)
        let continuation: String?
        if verdict.complete {
            continuation = nil
        } else {
            continuation = GoalVerificationPromptBuilder.continuationMessage(
                language: language, reason: verdict.reason)
        }
        return Outcome(verdict: verdict, continuation: continuation)
    }
}
