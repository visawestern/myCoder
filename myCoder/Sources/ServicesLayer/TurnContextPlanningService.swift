import Foundation

import MyCoderCore
import MyCoderStorage
/// Shared planning inputs for real sends and context preview.
package enum TurnContextPlanningService {
    /// - Input: сообщение, доска, память, записи индекса, прошлые ходы, ledger, фокус-файлы и колбэк модели.
    /// - Output: результат локального планирования запроса.
    /// - What: собирает каталог навыков и свидетельства и строит план запроса.
    /// - Dependencies: `TurnEvidence`, `ContextBoard`, `LocalQueryPlanResult`; explicit source only.
    package static func plan(message: String,
                                    board: ContextBoard,
                                    memories: [ProjectMemoryChunk],
                                    records: [FileIndexRecord],
                                    priorTurns: [ChatHistoryBuilder.Turn],
                                    ledger: TaskLedger?,
                                    focusFiles: [String] = [],
                                    skillsRoot: URL? = nil,
                                    graphRead: TurnContextGraphRead = .maintenance,
                                    retries: InternalReviewRetries = InternalReviewRetries(),
                                    defaultComplete: (@Sendable ([DirectChatMessage], TimeInterval?) async throws -> String)? = nil,
                                    complete: (@Sendable ([DirectChatMessage]) async throws -> String)? = nil,
                                    admitDispatch: @Sendable @escaping () async -> Bool = { true }) async -> LocalQueryPlanResult {
        let context = buildContext(
            message: message, board: board, memories: memories, records: records,
            priorTurns: priorTurns, ledger: ledger, focusFiles: focusFiles,
            skillsRoot: skillsRoot, graphRead: graphRead)
        // M1: per-role routing may inject the routed .planning transport; nil
        // keeps the default internal-model completion. Passthrough only — the
        // fallback semantics (catch → .fallback(reason:)) stay in the planner.
        let guardedRoute: (@Sendable ([DirectChatMessage]) async throws -> String)? = complete.map { routed in
            { @Sendable messages in
                guard await admitDispatch(), !Task.isCancelled else { throw CancellationError() }
                return try await routed(messages)
            }
        }
        return await InternalContextPlanner.plan(message: message, context: context, retries: retries,
            defaultComplete: { messages, timeout in
                guard await admitDispatch(), !Task.isCancelled else { throw CancellationError() }
                if let defaultComplete { return try await defaultComplete(messages, timeout) }
                // Assigned runner has its own nested physical failover. The
                // same exact owner grant is required at each actual route.
                return try await InternalModelRunner.complete(messages: messages, timeout: timeout,
                                                               admitDispatch: admitDispatch)
            }, complete: guardedRoute)
    }

    /// - Input: материалы хода, каталог навыков и источник графа кода.
    /// - Output: контекст для запроса модели планирования.
    /// - What: собирает реальные источники, но не вызывает модель.
    /// - Dependencies: TurnEvidence, ProjectMemoryRanker, LocalPlannerContextBuilder.
    static func buildContext(
        message: String, board: ContextBoard, memories: [ProjectMemoryChunk],
        records: [FileIndexRecord], priorTurns: [ChatHistoryBuilder.Turn],
        ledger: TaskLedger?, focusFiles: [String], skillsRoot: URL?,
        graphRead: TurnContextGraphRead = .maintenance,
        buildGraph: ((String, String, [FileIndexRecord]) throws -> String)? = nil,
        readExplicitSkills: (URL) -> [TurnEvidence.SkillEntry] = TurnEvidence.skillCatalog
    ) -> LocalPlannerContext {
        // The app's versioned database shelf is separate from the optional
        // explicit filesystem source. Never discover installed HOME skills implicitly.
        let catalog = skillsRoot.map(readExplicitSkills) ?? []
        let dialogue = priorTurns.filter {
            $0.evidence == .dialogue && ($0.role != "assistant" || $0.isFinished)
        }
        let recent = ProjectContinuationEvidence.contextSection(priorTurns, language: .english,
            maximumBytes: 1500)?.body ?? TurnContextCompiler.historySection(dialogue).body
        let facts = ProjectMemoryRanker.rank(memories, query: message, limit: 5)
            .map { "[\($0.kind)] \($0.text)" }.joined(separator: "\n")
        let taskContext = taskEvidence(history: recent, ledger: ledger?.summaryText ?? "", facts: facts,
                                       rules: TurnEvidence.projectInstructions(projectPath: board.projectPath)?.body ?? "",
                                       skills: catalog.map { "Skill \($0.id): \($0.summary)" }.joined(separator: "\n"))
        let readGraph = buildGraph ?? { path, query, files in
            try TurnEvidence.graph(projectPath: path, query: query, records: files, graphRead: graphRead).body
        }
        let graphContext = (try? readGraph(board.projectPath, message, records)) // best-effort: explicit graph-unavailable fallback below
            ?? "Граф недоступен; проверь зависимости поиском в коде."
        return LocalPlannerContextBuilder.build(message: message, board: board, memories: memories,
                                               taskContext: taskContext, graphContext: graphContext,
                                               skillIDs: catalog.map(\.id), focusFiles: focusFiles)
    }

    /// Reserve room for every source so a long transcript cannot evict rules or memory.
    /// - Input: `history` — String, `ledger` — String, `facts` — String, `rules` — String, `skills` — String
    /// - Output: String
    /// - What: Reserve room for every source so a long transcript cannot evict rules or memory.
    /// - Dependencies: нет
    package static func taskEvidence(history: String, ledger: String, facts: String, rules: String, skills: String) -> String {
        let sources: [(String, String, Int)] = [
            ("Последний диалог", history, 1800), ("Состояние задачи", ledger, 700),
            ("Память", facts, 900), ("Правила проекта", rules, 900), ("Навыки", skills, 1200)
        ]
        return sources.compactMap { title, body, cap in
            guard !body.isEmpty else { return nil }
            let clipped = title == "Последний диалог" ? String(body.suffix(cap)) : String(body.prefix(cap))
            return "\(title):\n\(clipped)" + (body.count > cap ? "\n[сокращено]" : "")
        }.joined(separator: "\n\n")
    }
}
