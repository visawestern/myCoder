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
                                    retries: InternalReviewRetries = InternalReviewRetries(),
                                    complete: (@Sendable ([DirectChatMessage]) async throws -> String)? = nil) async -> LocalQueryPlanResult {
        let skillsRoot = MyCoderPaths.skillsDir(homeDirectory: FileManager.default.homeDirectoryForCurrentUser)
        let catalog = TurnEvidence.skillCatalog(directory: skillsRoot)
        let recent = TurnContextCompiler.historySection(priorTurns).body
        let facts = ProjectMemoryRanker.rank(memories, query: message, limit: 5)
            .map { "[\($0.kind)] \($0.text)" }.joined(separator: "\n")
        let taskContext = taskEvidence(history: recent, ledger: ledger?.summaryText ?? "", facts: facts,
                                       rules: TurnEvidence.projectInstructions(projectPath: board.projectPath)?.body ?? "",
                                       skills: catalog.map { "Skill \($0.id): \($0.summary)" }.joined(separator: "\n"))
        let graphContext = (try? TurnEvidence.graph(projectPath: board.projectPath,
                                                    query: message, records: records).body)
            ?? "Граф недоступен; проверь зависимости поиском в коде."
        let context = LocalPlannerContextBuilder.build(message: message, board: board, memories: memories,
                                                       taskContext: taskContext, graphContext: graphContext,
                                                       skillIDs: catalog.map(\.id),
                                                       focusFiles: focusFiles)
        // M1: per-role routing may inject the routed .planning transport; nil
        // keeps the default internal-model completion. Passthrough only — the
        // fallback semantics (catch → .fallback(reason:)) stay in the planner.
        if let complete {
            return await InternalContextPlanner.plan(message: message, context: context, retries: retries, complete: complete)
        }
        return await InternalContextPlanner.plan(message: message, context: context, retries: retries)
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
