import Foundation
import MyCoderCore

/// The state of one task, distilled from the conversation instead of resending
/// it. It keeps the goal, constraints verbatim, decisions, entities, artifacts,
/// open questions and which source messages each fact came from.
///
/// The ledger is deterministic and append-only: a later build merges into the
/// previous one, so pruning old messages from the visible feed cannot forget a
/// constraint the user stated earlier.
package struct TaskLedger: Codable, Equatable, Sendable {
    package let sessionID: String
    package var projectPath: String
    package var goal: String?
    package var constraints: [String]
    package var decisions: [String]
    package var entities: [String]
    package var artifacts: [String]
    package var openQuestions: [String]
    /// Message ids that contributed at least one field.
    package var coverage: [String]
    /// Every message id the ledger was built from.
    package var sourceMessageIDs: [String]
    package var updatedAt: Int64

    package init(sessionID: String, projectPath: String, goal: String? = nil,
                 constraints: [String], decisions: [String], entities: [String],
                 artifacts: [String], openQuestions: [String], coverage: [String],
                 sourceMessageIDs: [String], updatedAt: Int64) {
        self.sessionID = sessionID
        self.projectPath = projectPath
        self.goal = goal
        self.constraints = constraints
        self.decisions = decisions
        self.entities = entities
        self.artifacts = artifacts
        self.openQuestions = openQuestions
        self.coverage = coverage
        self.sourceMessageIDs = sourceMessageIDs
        self.updatedAt = updatedAt
    }

    package var isEmpty: Bool {
        goal?.isEmpty ?? true
            && constraints.isEmpty && decisions.isEmpty && entities.isEmpty
            && artifacts.isEmpty && openQuestions.isEmpty
    }

    /// Stable text used by the context pack. Constraints and decisions stay
    /// verbatim; nothing is silently shortened.
    package var summaryText: String { summary(language: .russian) }

    /// - Input: language captured at the beginning of this turn.
    /// - Output: a labeled ledger with the original literal facts.
    /// - What: translate the application's labels only.
    /// - Dependencies: AppLanguage.
    package func summary(language: AppLanguage) -> String {
        let ru = language == .russian
        var lines: [String] = []
        if let goal, !goal.isEmpty {
            lines.append(ru ? "- Цель: \(goal)" : "- Goal: \(goal)")
        }
        if !constraints.isEmpty {
            lines.append(ru ? "- Ограничения (дословно):" : "- Constraints (verbatim):")
            lines.append(contentsOf: constraints.map { "  - \($0)" })
        }
        if !decisions.isEmpty {
            lines.append(ru ? "- Решения:" : "- Decisions:")
            lines.append(contentsOf: decisions.map { "  - \($0)" })
        }
        if !entities.isEmpty {
            lines.append(ru ? "- Сущности: \(entities.joined(separator: ", "))" : "- Entities: \(entities.joined(separator: ", "))")
        }
        if !artifacts.isEmpty {
            lines.append(ru ? "- Артефакты: \(artifacts.joined(separator: ", "))" : "- Artifacts: \(artifacts.joined(separator: ", "))")
        }
        if !openQuestions.isEmpty {
            lines.append(ru ? "- Открытые вопросы:" : "- Open questions:")
            lines.append(contentsOf: openQuestions.map { "  - \($0)" })
        }
        if !coverage.isEmpty {
            lines.append(ru ? "- Покрытие: \(coverage.count) сообщений, \(artifacts.count) файлов" : "- Coverage: \(coverage.count) messages, \(artifacts.count) files")
        }
        return lines.joined(separator: "\n")
    }
}

package enum TaskLedgerExtraction {

    /// Cues are matched case-insensitively against the whole message; the
    /// message is stored verbatim, never reworded.
    private static let constraintCues = [
        "must", "must not", "never", "always", "constraint",
        "нельзя", "обязательн", "должен", "должна", "не трогай",
        "не ломай", "только "
    ]
    private static let decisionCues = [
        "decision:", "решение:", "решили", "we decided", "будем использ",
        "выбрали"
    ]

    /// - Input: id сессии, проект, цель, сообщения, память.
    /// - Output: построенный ledger.
    /// - What: собирает факты хода и покрытие задач из сообщений и памяти.
    /// - Dependencies: `Message`, `ProjectMemoryChunk`, `TaskLedger`.
    package static func build(sessionID: String,
                      projectPath: String,
                      goal: String?,
                      messages: [Message],
                      memories: [ProjectMemoryChunk] = [],
                      previous: TaskLedger? = nil,
                      now: Int64 = Int64(Date().timeIntervalSince1970)) -> TaskLedger {
        var constraints: [String] = previous?.constraints ?? []
        var decisions: [String] = previous?.decisions ?? []
        var entities: [String] = previous?.entities ?? []
        var artifacts: [String] = previous?.artifacts ?? []
        var openQuestions: [String] = previous?.openQuestions ?? []
        var coverage: [String] = previous?.coverage ?? []
        var sourceIDs: [String] = previous?.sourceMessageIDs ?? []

        /// - Input: значение и список.
        /// - Output: нет.
        /// - What: добавляет trimmed-значение, если оно непустое и не дубль.
        /// - Dependencies: нет.
        func add(_ value: String, to list: inout [String]) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !list.contains(trimmed) else { return }
            list.append(trimmed)
        }

        /// - Input: `id`.
        /// - Output: нет.
        /// - What: добавляет id в покрытие.
        /// - Dependencies: `add`, `coverage`.
        func markCovered(_ id: String) {
            add(id, to: &coverage)
        }

        let resolvedGoal: String? = {
            if let goal = goal?.trimmingCharacters(in: .whitespacesAndNewlines), !goal.isEmpty {
                return goal
            }
            if let previousGoal = previous?.goal, !previousGoal.isEmpty { return previousGoal }
            return messages.first { $0.role == .user }?
                .content.trimmingCharacters(in: .whitespacesAndNewlines)
        }()

        for memory in memories where memory.kind == "decision" {
            add(memory.text, to: &decisions)
            if let id = memory.sourceMessageID, !id.isEmpty {
                markCovered(id)
                add(id, to: &sourceIDs)
            }
        }

        for message in messages {
            add(message.id, to: &sourceIDs)
            switch message.role {
            case .system:
                continue
            case .user, .assistant:
                break
            }

            let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let lower = text.lowercased()
            var contributed = false

            if message.role == .user,
               constraintCues.contains(where: { lower.contains($0) }) {
                add(text, to: &constraints)
                contributed = true
            }
            if decisionCues.contains(where: { lower.contains($0) }) {
                add(text, to: &decisions)
                contributed = true
            }
            if message.role == .user {
                let plan = ContextQueryPlanner.plan(for: text)
                for symbol in plan.symbols {
                    add(symbol, to: &entities)
                    contributed = true
                }
                for file in plan.files where isConcreteArtifact(file) {
                    add(file, to: &artifacts)
                    contributed = true
                }
                for line in text.split(separator: "\n") {
                    let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedLine.contains("?") || trimmedLine.lowercased().hasPrefix("todo") {
                        add(trimmedLine, to: &openQuestions)
                        contributed = true
                    }
                }
            }
            // A file the assistant actually created/updated is task state.
            // Scanning only user messages made the model forget
            // `aquarium_3d.html` right after writing it (live 2026-11-12).
            if message.role == .assistant {
                for path in assistantArtifactPaths(in: text) {
                    add(path, to: &artifacts)
                    contributed = true
                }
            }
            if contributed { markCovered(message.id) }
        }

        return TaskLedger(
            sessionID: sessionID,
            projectPath: projectPath,
            goal: resolvedGoal?.isEmpty == false ? resolvedGoal : previous?.goal,
            constraints: constraints,
            decisions: decisions,
            entities: entities,
            artifacts: artifacts,
            openQuestions: openQuestions,
            coverage: coverage,
            sourceMessageIDs: sourceIDs,
            updatedAt: now
        )
    }

    /// A path mentioned by the user is an artifact, but only if it could be a
    /// project-relative file. `..` and absolute paths are not recorded.
    /// - Input: `path` — String
    /// - Output: Bool
    /// - What: A path mentioned by the user is an artifact, but only if it could be a project-relative file. `..` and absolute paths are not recorded.
    /// - Dependencies: нет
    private static func isConcreteArtifact(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/") else { return false }
        return !path.split(separator: "/").contains("..")
    }

    /// Inline code spans in an assistant answer that name a concrete file.
    ///
    /// - Input: the assistant message body.
    /// - Output: relative file paths in order of appearance, without duplicates.
    /// - Purpose: record artifacts the model actually created or updated,
    ///   without treating every inline token (`todo_write`) as a file.
    /// - Depends on: `isConcreteArtifact`; pure and unit-testable.
    /// - Input: `text` — String
    /// - Output: [String]
    /// - What: Inline code spans in an assistant answer that name a concrete file.
    /// - Dependencies: нет
    private static func assistantArtifactPaths(in text: String) -> [String] {
        var paths: [String] = []
        var rest = text[...]
        while let open = rest.firstIndex(of: "`") {
            let afterOpen = rest.index(after: open)
            guard let close = rest[afterOpen...].firstIndex(of: "`") else { break }
            let token = String(rest[afterOpen..<close])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = token.hasPrefix("./") ? String(token.dropFirst(2)) : token
            if isConcreteArtifact(normalized), looksLikeFileName(normalized),
               !paths.contains(normalized) {
                paths.append(normalized)
            }
            rest = rest[rest.index(after: close)...]
        }
        return paths
    }

    /// True when the token has a filename shape: no spaces, not a URL, and a
    /// short alphanumeric extension (`.html`, `.swift`, `.md`, `.json`).
    /// - Input: `path` — String
    /// - Output: Bool
    /// - What: True when the token has a filename shape: no spaces, not a URL, and a short alphanumeric extension (`.html`, `.swift`, `.md`, `.json`).
    /// - Dependencies: нет
    private static func looksLikeFileName(_ path: String) -> Bool {
        guard !path.contains(where: { $0.isWhitespace }), !path.contains("://") else {
            return false
        }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
        let ext = name[name.index(after: dot)...]
        return (1...8).contains(ext.count)
            && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }
}

/// Policy for using the ledger in place of the raw transcript.
package enum TaskLedgerPolicy {

    /// Short conversations still carry useful immediacy, so the raw turns are
    /// kept. Once the history is long, the ledger plus the current request and
    /// the evidence is what the model receives instead of twenty messages.
    package static let minimumTurnsToReplace = 6

    /// - Input: summary и число прошлых ходов.
    /// - Output: true, если сводка непустая и ходов достаточно.
    /// - What: решает, заменять ли сырую историю сводкой.
    /// - Dependencies: `minimumTurnsToReplace`.
    package static func replacesRawHistory(summary: String?, priorTurnCount: Int) -> Bool {
        guard let summary, !summary.isEmpty else { return false }
        return priorTurnCount >= minimumTurnsToReplace
    }
}
