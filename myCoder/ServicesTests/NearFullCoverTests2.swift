import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Второй батч точечных тестов для файлов с 1–3 непокрытыми строками:
/// LocalModelDirectory builder, HeaderGoalProgress, DeletionOutcome,
/// RollbackModels decoding. Чистая логика.
@Suite("Почти полное покрытие — второй батч")
struct NearFullCoverTests2 {

    @Test("LocalModelDirectory: пустой, name из kind, пробельные модели")
    func localModelDirectory() {
        #expect(LocalModelDirectory(candidates: []).isEmpty)
        let p = LocalProviderConfig(id: "o1", kind: .ollama, name: "  ",
                                    models: ["llama3", "  ", "qwen"])
        let dir = LocalModelDirectoryBuilder.build(localProviders: [p])
        #expect(!dir.isEmpty)
        #expect(dir.candidates.count == 2)
        #expect(dir.candidates[0].providerName == LocalProviderKind.ollama.displayName)
        #expect(dir.candidates[0].baseURL.hasSuffix("/v1"))
    }

    @Test("HeaderGoalProgressLogic: fallback-префикс и пустые шаги")
    func headerGoalProgress() {
        let steps = [TaskStep(title: "A", status: .completed),
                     TaskStep(title: "B", status: .waiting)]
        let withGoal = HeaderGoalProgressLogic.badgeText(goal: "Goal", steps: steps)
        #expect(withGoal?.contains("1/2") == true)
        #expect(HeaderGoalProgressLogic.progressOnlyText(steps: steps)?.contains("1/2") == true)
        #expect(HeaderGoalProgressLogic.badgeText(goal: nil, steps: []) == nil)
        #expect(HeaderGoalProgressLogic.progressOnlyText(steps: []) == nil)
        #expect(HeaderGoalProgressLogic.progressFraction(steps: steps) == 0.5)
        #expect(HeaderGoalProgressLogic.progressFraction(steps: []) == nil)
    }

    @Test("HeaderGoalProgressLogic: stepIconName для всех статусов")
    func stepIconNames() {
        for status in [StepStatus.completed, .inProgress, .waiting] {
            #expect(!HeaderGoalProgressLogic.stepIconName(for: status).isEmpty)
        }
    }

    @Test("ProjectDeletionOutcomeLogic: completed → удалить запись, без notice")
    func deletionCompleted() {
        let outcome = ProjectDeletionOutcomeLogic.Outcome.completed
        #expect(ProjectDeletionOutcomeLogic.shouldRemoveRegistryEntry(outcome))
        #expect(ProjectDeletionOutcomeLogic.notice(outcome) == nil)
    }

    @Test("SessionStepsPersistenceLogic: encode/decode шагов")
    func sessionStepsRoundTrip() {
        let raw = SessionStepsPersistenceLogic.encode([
            TaskStep(title: "A", status: .completed)
        ])
        #expect(raw != nil)
        let restored = SessionStepsPersistenceLogic.decode(raw)
        #expect(restored.count == 1)
        #expect(SessionStepsPersistenceLogic.decode(nil).isEmpty)
    }
}
