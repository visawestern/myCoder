import Foundation

import MyCoderCore
import MyCoderStorage
/// Shared planning inputs for real sends and context preview.
package enum TurnContextPlanningService {
    /// - Input: сообщение, доска, память, записи индекса, прошлые ходы, ledger, фокус-файлы и колбэк модели.
    /// - Output: результат локального планирования запроса.
    /// - What: собирает каталог навыков и свидетельства и строит план запроса.
    /// - Dependencies: `MyCoderPaths`, `TurnEvidence`, `ContextBoard`, `LocalQueryPlanResult`.
    package static func plan(message: String,
                                    board: ContextBoard,
                                    memories: [ProjectMemoryChunk],
                                    records: [FileIndexRecord],
                                    priorTurns: [ChatHistoryBuilder.Turn],
                                    ledger: TaskLedger?,
                                    focusFiles: [String] = [],
                                    skillsRoot: URL = MyCoderPaths.skillsDir(
                                        homeDirectory: FileManager.default.homeDirectoryForCurrentUser
                                    ),
                                    retries: InternalReviewRetries = InternalReviewRetries(),
                                    defaultComplete: @Sendable ([DirectChatMessage], TimeInterval?) async throws -> String
                                        = InternalContextPlanner.assignedModelCompletion,
                                    complete: (@Sendable ([DirectChatMessage]) async throws -> String)? = nil) async -> LocalQueryPlanResult {
        let context = buildContext(
            message: message, board: board, memories: memories, records: records,
            priorTurns: priorTurns, ledger: ledger, focusFiles: focusFiles,
            skillsRoot: skillsRoot)
        // M1: per-role routing may inject the routed .planning transport; nil
        // keeps the default internal-model completion. Passthrough only — the
        // fallback semantics (catch → .fallback(reason:)) stay in the planner.
        return await InternalContextPlanner.plan(message: message, context: context, retries: retries,
                                                 defaultComplete: defaultComplete, complete: complete)
    }

    /// - Input: материалы хода, каталог навыков и источник графа кода.
    /// - Output: контекст для запроса модели планирования.
    /// - What: собирает реальные источники, но не вызывает модель.
    /// - Dependencies: TurnEvidence, ProjectMemoryRanker, LocalPlannerContextBuilder.
    static func buildContext(
        message: String, board: ContextBoard, memories: [ProjectMemoryChunk],
        records: [FileIndexRecord], priorTurns: [ChatHistoryBuilder.Turn],
        ledger: TaskLedger?, focusFiles: [String], skillsRoot: URL,
        buildGraph: (String, String, [FileIndexRecord]) throws -> String = { path, query, records in
            try TurnEvidence.graph(projectPath: path, query: query, records: records).body
        }
    ) -> LocalPlannerContext {
        let catalog = TurnEvidence.skillCatalog(directory: skillsRoot)
        let recent = TurnContextCompiler.historySection(priorTurns).body
        let facts = ProjectMemoryRanker.rank(memories, query: message, limit: 5)
            .map { "[\($0.kind)] \($0.text)" }.joined(separator: "\n")
        let taskContext = taskEvidence(history: recent, ledger: ledger?.summaryText ?? "", facts: facts,
                                       rules: TurnEvidence.projectInstructions(projectPath: board.projectPath)?.body ?? "",
                                       skills: catalog.map { "Skill \($0.id): \($0.summary)" }.joined(separator: "\n"))
        let graphContext = (try? buildGraph(board.projectPath, message, records))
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
