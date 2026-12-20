import Foundation
import os

/// What a local model may add to the deterministic query plan.
///
/// The plan is a *pointer list*: terms to rank with, symbols and files that
/// really exist in the project, and memory tags worth looking at. It never
/// carries code or line numbers — the host owns retrieval and citations, so a
/// model that invents a line range can only be ignored, never obeyed.
package struct LocalQueryPlan: Equatable, Sendable {
    package let intent: LocalQueryIntent
    package let terms: [String]
    package let symbols: [String]
    package let files: [String]
    package let memoryTags: [String]
    /// Questions for the main model to investigate; these are hypotheses,
    /// never statements that a dependency exists or may be deleted.
    package let questions: [String]
    /// Installed skill ids selected from the visible catalog only.
    package let skills: [String]
    /// Task-specific guidance on HOW to work: a bounded procedure selected
    /// by the internal model, subordinate to the user and project rules.
    package let instructions: [String]
    /// Состав harness под эту задачу — какие модули правил нужны ходу.
    /// Выбирает внутренняя модель (owner 2026-12-04) словами из словаря
    /// `TaskHarnessModule`; хост сверяет набор, добавляет обязательные
    /// правила и собирает ход. Пустой набор значит, что модель состав не
    /// назвала, и хост выводит его сам по каталогу задачи.
    package let modules: [TaskHarnessModule]
    /// Необязательные id фрагментов архива (белый список хоста), которые
    /// внутренняя модель считает полезными для этого хода. Максимум два
    /// уходят в ход; незнакомые id отбрасываются хостом молча.
    package let fragments: [String]
    /// Проверяемые критерии приёмки (оркестрация, 2026-12-15): внутренняя
    /// модель заранее говорит, по чему примет работу. Удалённая модель видит
    /// их в пакете, приёмщик проверяет ответ по каждому — без догадок о том,
    /// «что имелось в виду».
    package let acceptance: [String]

    package init(intent: LocalQueryIntent, terms: [String], symbols: [String], files: [String],
         memoryTags: [String], questions: [String] = [], skills: [String] = [],
         instructions: [String] = [], modules: [TaskHarnessModule] = [],
         fragments: [String] = [], acceptance: [String] = []) {
        self.intent = intent
        self.terms = terms
        self.symbols = symbols
        self.files = files
        self.memoryTags = memoryTags
        self.questions = questions
        self.skills = skills
        self.instructions = instructions
        self.modules = modules
        self.fragments = fragments
        self.acceptance = acceptance
    }

    package var isEmpty: Bool {
        terms.isEmpty && symbols.isEmpty && files.isEmpty && memoryTags.isEmpty
            && questions.isEmpty && skills.isEmpty && instructions.isEmpty
            && modules.isEmpty && fragments.isEmpty && acceptance.isEmpty
    }
}

/// A fixed vocabulary keeps the intent field comparable between models; an
/// unknown word becomes `.other` instead of leaking into the pack.
package enum LocalQueryIntent: String, CaseIterable, Equatable, Sendable {
    case fix
    case add
    case explain
    case test
    case refactor
    /// Исследование или сравнение подходов: результат — документ
    /// исследования с источниками, правок кода нет.
    case research
    /// Ревью/аудит: находки по доказательствам с файлом и строкой, правок нет.
    case review
    case other

    /// - Input: сырой интент.
    /// - Output: распознанный интент; `.other` для неизвестного.
    /// - What: trim + lowercase + rawValue.
    /// - Dependencies: `LocalQueryIntent`.
    package static func normalized(_ raw: String) -> LocalQueryIntent {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return LocalQueryIntent(rawValue: value) ?? .other
    }
}

/// One project entity the planner is allowed to name. Only the path, the kind
/// and the name travel to the model — never a body or a line range.
package struct LocalPlannerEntity: Equatable, Sendable {
    package enum Kind: String, Equatable, Sendable {
        case file
        case symbol
    }

    package let kind: Kind
    package let path: String
    package let name: String
    package init(kind: Kind, path: String, name: String) {
        self.kind = kind
        self.path = path
        self.name = name
    }
}

/// The bounded slice of the project the planner sees: top-K files, a few
/// symbols each, and the memory tags that already exist.
package struct LocalPlannerContext: Equatable, Sendable {
    package let entities: [LocalPlannerEntity]
    package let memoryTags: [String]
    /// Bounded at prompt construction: recent dialog, relevant memory text,
    /// and project rules supplied by the turn owner.
    package let taskContext: String
    package let graphContext: String
    package let skillIDs: [String]

    package init(entities: [LocalPlannerEntity], memoryTags: [String],
         taskContext: String = "", graphContext: String = "", skillIDs: [String] = []) {
        self.entities = entities
        self.memoryTags = memoryTags
        self.taskContext = taskContext
        self.graphContext = graphContext
        self.skillIDs = Array(Set(skillIDs.filter {
            !$0.isEmpty && $0.count <= 80 && !$0.contains("\n") && !$0.contains("\r")
        })).sorted().prefix(LocalPlannerPromptBuilder.maxSkillCatalogItems).map { $0 }
    }

    package var files: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for entity in entities where entity.kind == .file {
            guard seen.insert(entity.path).inserted else { continue }
            result.append(entity.path)
        }
        return result
    }

    package var symbolNames: [String] {
        var result: [String] = []
        var seen = Set<String>()
        for entity in entities where entity.kind == .symbol {
            guard seen.insert(entity.name).inserted else { continue }
            result.append(entity.name)
        }
        return result
    }

    package var knownPaths: Set<String> {
        Set(entities.filter { $0.kind == .file }.map(\.path))
    }

    /// Symbol name → canonical spelling, so a case-insensitive match still
    /// yields the identifier exactly as it appears in source.
    package var symbolLookup: [String: String] {
        var result: [String: String] = [:]
        for entity in entities where entity.kind == .symbol {
            let key = entity.name.lowercased()
            if result[key] == nil { result[key] = entity.name }
        }
        return result
    }
}

/// Builds the bounded planner context. Lexical matches use the compiler's
/// top-K ranking. Without matches, a stable directory of up to 64 real files
/// lets the internal model discover semantic links across request languages.
/// The prompt states the directory limit; it never claims full graph coverage.
package enum LocalPlannerContextBuilder {

    package static let maxFiles = 8
    package static let maxSymbolsPerFile = 4
    package static let maxMemoryTags = 8
    /// A semantic planner needs real names even when the request's language
    /// has no lexical overlap with the source. This is a directory, not code.
    package static let maxDiscoveryFiles = 64

    /// - Input: сообщение, доска, память, лимит файлов, контекст задачи/графа, навыки, фокус-файлы.
    /// - Output: контекст локального планировщика.
    /// - What: планирует запрос, ранжирует кандидатов и собирает сущности.
    /// - Dependencies: `ContextQueryPlanner`, `CandidateRanker`, `ContextBoard`, `LocalPlannerContext`.
    package static func build(message: String,
                      board: ContextBoard,
                      memories: [ProjectMemoryChunk],
                      maxFiles: Int = maxFiles,
                      taskContext: String = "",
                      graphContext: String = "",
                      skillIDs: [String] = [],
                      focusFiles: [String] = []) -> LocalPlannerContext {
        let plan = ContextQueryPlanner.plan(for: message)
        let query = (plan.terms + plan.symbols).joined(separator: " ")
        let candidates = CandidateRanker.rank(
            board: board,
            query: query,
            limit: max(1, maxFiles),
            budgetBytes: Int.max
        )

        var entities: [LocalPlannerEntity] = []
        var seenSymbols = Set<String>()
        /// - Input: путь и символы.
        /// - Output: нет.
        /// - What: добавляет файловую сущность и её символы в entities.
        /// - Dependencies: `entities`, `maxSymbolsPerFile`, `LocalPlannerEntity`.
        func append(path: String, symbols: [SymbolDeclaration]) {
            entities.append(LocalPlannerEntity(
                kind: .file, path: path, name: (path as NSString).lastPathComponent
            ))
            for symbol in symbols.prefix(maxSymbolsPerFile) {
                let key = "\(path)|\(symbol.name)"
                guard seenSymbols.insert(key).inserted else { continue }
                entities.append(LocalPlannerEntity(kind: .symbol, path: path, name: symbol.name))
            }
        }
        // Файлы, с которыми чат работал последними, идут первыми: на
        // «продолжай» лексика пуста, а нужные файлы известны (2026-12-15).
        var focusPaths = Set<String>()
        for path in focusFiles {
            guard let entry = board.entries.first(where: { $0.path == path }),
                  focusPaths.insert(path).inserted else { continue }
            append(path: path, symbols: entry.symbols)
        }
        let focusNote = focusPaths.isEmpty ? "" :
            "Файлы, с которыми чат работал последними (читал или правил): \(focusFiles.filter { focusPaths.contains($0) }.joined(separator: ", "))."
        var discoveryNote = ""
        if candidates.isEmpty {
            let eligible = board.entries.filter {
                !ProjectFileIndexLogic.isSecretFile(relativePath: $0.path)
                    && $0.language.caseInsensitiveCompare("binary") != .orderedSame
                    && $0.size <= CandidateRanker.maxCandidateFileBytes
            }.sorted { $0.path < $1.path }
            let visible = Array(eligible.prefix(maxDiscoveryFiles))
            for entry in visible where !focusPaths.contains(entry.path) {
                append(path: entry.path, symbols: entry.symbols)
            }
            if !eligible.isEmpty {
                discoveryNote = "Семантический обзор: точных совпадений запроса нет; каталог показывает \(visible.count) из \(eligible.count) файлов. Отсутствие файла в этом ограниченном каталоге не доказывает отсутствие зависимости."
            }
        } else {
            for candidate in candidates where !focusPaths.contains(candidate.path) {
                // A filename match is useful even if none of its symbols
                // matched a query token: show its real declarations too.
                let symbols = candidate.matchedSymbols.isEmpty
                    ? board.entries.first(where: { $0.path == candidate.path })?.symbols ?? []
                    : candidate.matchedSymbols
                append(path: candidate.path, symbols: symbols)
            }
        }

        var tags: [String] = []
        var seenTags = Set<String>()
        for chunk in memories {
            for tag in chunk.tags where !tag.isEmpty {
                guard seenTags.insert(tag).inserted else { continue }
                tags.append(tag)
                if tags.count >= maxMemoryTags { break }
            }
            if tags.count >= maxMemoryTags { break }
        }

        return LocalPlannerContext(entities: entities, memoryTags: tags,
                                   taskContext: [focusNote, discoveryNote, taskContext].filter { !$0.isEmpty }.joined(separator: "\n\n"),
                                   graphContext: graphContext,
                                   skillIDs: skillIDs)
    }
}



/// How the plan for this turn was produced. The UI shows the fallback reason,
/// so a degraded turn never looks like a model-driven one.
package enum LocalQueryPlanStatus: Equatable, Sendable {
    case local(model: String)
    case fallback(reason: String)
}

package struct LocalQueryPlanResult: Equatable, Sendable {
    /// nil means the deterministic plan stands unchanged.
    package let plan: LocalQueryPlan?
    package let status: LocalQueryPlanStatus
    /// Entities the model named that the bounded context does not contain.
    package let dropped: [String]
    package init(plan: LocalQueryPlan? = nil, status: LocalQueryPlanStatus, dropped: [String]) {
        self.plan = plan
        self.status = status
        self.dropped = dropped
    }
}

package enum LocalQueryPlannerError: LocalizedError, Equatable {
    case timedOut
    case noLocalModel
    case noEntities

    package var errorDescription: String? {
        switch self {
        case .timedOut: return "timeout"
        case .noLocalModel: return "no local model"
        case .noEntities: return "no entities to plan with"
        }
    }
}

/// Optional local planner. It runs one non-streaming turn against the user's
/// own local model, inside a hard timeout, and returns either a validated plan
/// or a fallback status. It can never block or break the send.
package struct LocalQueryPlanner {

    package static let defaultTimeout: TimeInterval = 8

    package let runner: LocalModelRunner
    package let timeout: TimeInterval

    package init(runner: LocalModelRunner, timeout: TimeInterval = defaultTimeout) {
        self.runner = runner
        self.timeout = timeout
    }

    /// - Input: сообщение и контекст.
    /// - Output: результат локального плана.
    /// - What: без сущностей отдаёт fallback, иначе строит план по сообщению.
    /// - Dependencies: `LocalPlannerContext`, `fallback`, `LocalQueryPlanResult`.
    package func plan(message: String, context: LocalPlannerContext) async -> LocalQueryPlanResult {
        guard !context.entities.isEmpty else {
            return Self.fallback(.noEntities)
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return Self.fallback(.noEntities) }

        let prompt = LocalPlannerPromptBuilder.build(message: trimmed, context: context)
        let outcome: LocalModelRunner.Outcome
        do {
            outcome = try await withTimeout { [runner] in
                try await runner.run(prompt: prompt.user, system: prompt.system)
            }
        } catch {
            let reason = (error as? LocalQueryPlannerError) == .timedOut
                ? LocalQueryPlannerError.timedOut.localizedDescription
                : error.localizedDescription
            Logger(subsystem: "com.mycoder", category: "LocalQueryPlanner")
                .debug("planner fallback: \(reason, privacy: .public)")
            return Self.fallback(reason)
        }

        let parsed: LocalQueryPlan
        var unknownModules: [String] = []
        do {
            let detailed = try LocalQueryPlanParser.parseDetailed(outcome.text)
            parsed = detailed.plan
            unknownModules = detailed.unknownModules
        } catch {
            let reason = error.localizedDescription
            Logger(subsystem: "com.mycoder", category: "LocalQueryPlanner")
                .debug("planner answer rejected: \(reason, privacy: .public)")
            return Self.fallback(reason)
        }

        let resolved = LocalQueryPlanParser.resolve(parsed, context: context)
        guard !resolved.plan.isEmpty else { return Self.fallback("empty plan") }
        return LocalQueryPlanResult(
            plan: resolved.plan,
            status: .local(model: outcome.candidate.model),
            dropped: resolved.dropped + unknownModules.map { "module:\($0)" }
        )
    }

    /// - Input: ошибка планировщика.
    /// - Output: результат-фолбэк с причиной.
    /// - What: упаковывает localizedDescription в статус `.fallback`.
    /// - Dependencies: `LocalQueryPlanResult`.
    private static func fallback(_ error: LocalQueryPlannerError) -> LocalQueryPlanResult {
        LocalQueryPlanResult(plan: nil, status: .fallback(reason: error.localizedDescription), dropped: [])
    }

    /// - Input: причина.
    /// - Output: результат-фолбэк.
    /// - What: упаковывает строку в статус `.fallback`.
    /// - Dependencies: `LocalQueryPlanResult`.
    private static func fallback(_ reason: String) -> LocalQueryPlanResult {
        LocalQueryPlanResult(plan: nil, status: .fallback(reason: reason), dropped: [])
    }

    /// Races the model against a sleep; whichever finishes first wins and the
    /// loser is cancelled. A hung local server therefore costs at most
    /// `timeout` seconds and the deterministic plan takes over.
    /// - Input: нет
    /// - Output: нет
    /// - What: Races the model against a sleep; whichever finishes first wins and the loser is cancelled. A hung local server therefore costs at most `timeout` seconds and the deterministic plan takes over.
    /// - Dependencies: `UInt64`, `LocalQueryPlannerError.timedOut`
    private func withTimeout<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let seconds = max(0.001, timeout)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw LocalQueryPlannerError.timedOut
            }
            defer { group.cancelAll() }
            guard let value = try await group.next() else {
                throw LocalQueryPlannerError.timedOut
            }
            return value
        }
    }
}

/// Storage key and default for the planner switch. On by default (user
/// directive 2026-11-03): the internal model is the component that turns the
/// request into a plan for context assembly, and an opt-in switch meant it
/// never ran. A slow or absent model degrades to a visible fallback, which is
/// honest — silently skipping the planner is not.
package enum LocalPlannerSettings {
    package static let storageKey = "com.mycoder.localQueryPlannerEnabled"
    package static let defaultEnabled = true

    /// - Input: `defaults`.
    /// - Output: сохранённый флаг или `defaultEnabled`.
    /// - What: читает настройку локального планировщика.
    /// - Dependencies: `storageKey`, `defaultEnabled`.
    package static func isEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultEnabled
    }
}
