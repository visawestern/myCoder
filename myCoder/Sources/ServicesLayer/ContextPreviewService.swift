import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Runs the real context collection pipeline for a message without sending it.
/// POST /api/context-preview is a read-only estimate of the locally compiled
/// context (index, memory, planner, impact, legacy instruction and graph).
/// It has no persisted human or attempt-bound final guidance/wire receipt and
/// must not be represented as the exact physical request.
package enum ContextPreviewService {

    package struct ImpactPassInput: Sendable {
        package let projectPath: String
        package let message: String
        package let query: String
        package let records: [FileIndexRecord]
        package let intent: LocalQueryIntent?
        package let semanticTerms: [String]
    }

    package struct Request: Sendable {
        package let message: String
        package let projectPath: String
        package let isEnabled: Bool
        package let isPlannerEnabled: Bool
        package let systemPrompt: String
        package let skillsDirectory: URL?
        package let isPlanMode: Bool
        package let presentationLanguage: AppLanguage
        /// Пересобирает инструкцию после планирования: реальная отправка
        /// выбирает harness по «сообщение + план внутренней модели», и превью
        /// обязано показать тот же harness, а не черновик до планирования.
        package let systemPromptForPlan: (@Sendable (LocalQueryPlanResult?) -> String)?

        package init(message: String, projectPath: String, isEnabled: Bool, isPlannerEnabled: Bool, systemPrompt: String, skillsDirectory: URL? = nil, isPlanMode: Bool, systemPromptForPlan: (@Sendable (LocalQueryPlanResult?) -> String)? = nil,
                     presentationLanguage: AppLanguage = .russian) {
            self.message = message
            self.projectPath = projectPath
            self.isEnabled = isEnabled
            self.isPlannerEnabled = isPlannerEnabled
            self.systemPrompt = systemPrompt
            self.skillsDirectory = skillsDirectory
            self.isPlanMode = isPlanMode
            self.systemPromptForPlan = systemPromptForPlan
            self.presentationLanguage = presentationLanguage
        }
    }

    /// Thread-safe stage log: the compiler reports from a detached task while
    /// the caller waits for the result. Список под `Mutex` (книга, п. 4.2).
    package final class StageCollector: Sendable {
        private let storage = Mutex<[ContextStageLogLogic.Stage]>([])

        /// - Input: завершённый этап.
        /// - Output: нет.
        /// - What: дописывает этап под замком.
        /// - Dependencies: `Mutex`.
        package func append(_ stage: ContextStageLogLogic.Stage) {
            storage.withLock { $0.append(stage) }
        }

        /// - Input: нет.
        /// - Output: этапы в порядке поступления.
        /// - What: снимок списка под замком.
        /// - Dependencies: `Mutex`.
        package var stages: [ContextStageLogLogic.Stage] {
            storage.withLock { $0 }
        }
    }

    /// - Input: `request` — запрос превью.
    /// - Output: словарь с превью контекста или ошибкой.
    /// - What: валидирует сообщение и собирает этапы контекста в общем пятиминутном лимите.
    /// - Dependencies: `Request`, `ContextStageLogLogic`, `FileIndexRecord`.
    package static func run(_ request: Request) async -> [String: Any] {
        await run(request, now: { Date() }, analyzeImpact: { input in
            // A failing graph walk provides no optional impact evidence.
            try? ImpactAnalyzer.report( // best-effort: no optional impact evidence when analysis fails
                projectPath: input.projectPath, message: input.message, query: input.query,
                records: input.records, intent: input.intent, semanticTerms: input.semanticTerms
            )
        })
    }

    /// - Input: preview request, clock and synchronous impact analyzer.
    /// - Output: the same preview payload as the public route.
    /// - What: keeps the production budget race while permitting timed fixtures
    ///   to supply a clock and evidence without running a project graph walk.
    /// - Dependencies: `ImpactBudget`, `ContextCollectionBudget`.
    package static func run(
        _ request: Request,
        now: @Sendable () -> Date,
        analyzeImpact: @escaping @Sendable (ImpactPassInput) -> ImpactReport?
    ) async -> [String: Any] {
        let trimmed = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ["error": "message is required"]
        }
        // One shared five-minute ceiling for the whole collection (user
        // directive 2026-11-08): the stages below spend from what is left of
        // it, so the preview can never take longer than the send it mirrors.
        let collectionStartedAt = now()
        // Background work needs only this value, not the caller's prompt closure.
        let projectPath = request.projectPath
        let records: [FileIndexRecord] = projectPath.isEmpty
            ? []
            : await Task.detached(priority: .utility) {
                ProjectFileIndexStore.load(projectPath: projectPath)
            }.value
        var memories: [ProjectMemoryChunk] = []
        if !projectPath.isEmpty {
            memories = (try? await Task.detached(priority: .utility) { // best-effort: optional project memory unavailable
                try ProjectMemoryStore.loadChunks(projectPath: projectPath)
            }.value) ?? []
        }
        var localPlan: LocalQueryPlanResult?
        var board: ContextBoard?
        if request.isPlannerEnabled, !projectPath.isEmpty {
            let built: ContextBoard? = await ImpactBudget.runSync(
                budget: .seconds(ContextCollectionBudget.stageBudget(
                    ownLimit: ImpactBudget.defaultBudget,
                    startedAt: collectionStartedAt, now: now()
                ))
            ) {
                ContextBoardBuilder.build(projectPath: projectPath, records: records)
            }
            board = built
            localPlan = await TurnContextPlanningService.plan(message: trimmed, board: built ?? ContextBoard(projectPath: projectPath,
                                                                                                                entries: [],
                                                                                                                builtAt: Date()),
                                                              memories: memories,
                                                              records: records,
                                                              priorTurns: [], ledger: nil,
                                                              skillsRoot: request.skillsDirectory)
        }
        // Точка parity с отправкой: инструкция собирается после планирования,
        // когда план уже известен.
        let systemPrompt = request.systemPromptForPlan?(localPlan) ?? request.systemPrompt
        var impact: ImpactReport?
        if !projectPath.isEmpty {
            let query = {
                let plan = ContextQueryPlanner.plan(for: trimmed)
                return (plan.terms + plan.symbols).joined(separator: " ")
            }()
            // Live API audit 2026-11-04: this pass re-indexes the project and
            // walks the whole graph synchronously. Unbounded, it made the
            // 60 s preview deadline flaky on a 1008-file project — the same
            // message alternated between `compiled` and a timeout. The send
            // path already bounds it with ImpactBudget; the preview must use
            // the identical deadline. A timed-out pass is a gap in evidence,
            // never a dead endpoint.
            let pass = ImpactPassInput(
                projectPath: projectPath, message: trimmed, query: query, records: records,
                intent: localPlan?.plan?.intent,
                semanticTerms: (localPlan?.plan?.terms ?? []) + (localPlan?.plan?.symbols ?? []) + (localPlan?.plan?.files ?? [])
            )
            let bounded: ImpactReport?? = await ImpactBudget.runSync(
                budget: .seconds(ContextCollectionBudget.stageBudget(
                    ownLimit: ImpactBudget.defaultBudget,
                    startedAt: collectionStartedAt, now: now()
                ))
            ) { () -> ImpactReport? in
                analyzeImpact(pass)
            }
            impact = bounded ?? nil
        }
        let collector = StageCollector()
        let preparation = await SendContextPreparationLogic.prepareAsync(
            message: trimmed,
            records: records,
            projectPath: projectPath,
            isEnabled: request.isEnabled,
            memories: memories,
            ledger: nil,
            localPlan: localPlan,
            board: board,
            priorTurns: [],
            isPlanMode: request.isPlanMode,
            systemPrompt: systemPrompt,
            skillsDirectory: request.skillsDirectory,
            impact: impact,
            onStage: { collector.append($0) },
            language: request.presentationLanguage
        )
        var payload = ContextPreviewLogic.payload(
            message: trimmed,
            preparation: preparation,
            stages: collector.stages,
            systemPrompt: systemPrompt,
            language: request.presentationLanguage
        )
        payload["projectPath"] = projectPath
        payload["indexedFiles"] = records.count
        payload["memoryChunks"] = memories.count
        payload["planner"] = localPlan.map { plan -> String in
            switch plan.status {
            case .local(let model): return model
            case .fallback(let reason): return "fallback: \(reason)"
            }
        } ?? "off"
        payload["impactDependents"] = impact?.dependents.count ?? 0
        return payload
    }
}
