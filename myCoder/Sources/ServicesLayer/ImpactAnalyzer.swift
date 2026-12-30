import Foundation

import MyCoderCore
import MyCoderStorage
/// A real graph relation encountered by the bounded impact traversal.
package struct ImpactDependency: Equatable, Sendable {
    package let name: String
    package let kind: String
    package let path: String
    package let startLine: Int?
    package let endLine: Int?
    package let edge: CodeEdgeKind
    package let confidence: CodeEdgeConfidence
    package let depth: Int
    package let isTest: Bool
    package var sourceLabel: String = ""
    package var targetLabel: String = ""
    package var isOutgoing: Bool = false

    package init(name: String, kind: String, path: String, startLine: Int? = nil, endLine: Int? = nil, edge: CodeEdgeKind, confidence: CodeEdgeConfidence, depth: Int, isTest: Bool, sourceLabel: String = "", targetLabel: String = "", isOutgoing: Bool = false) {
        self.name = name
        self.kind = kind
        self.path = path
        self.startLine = startLine
        self.endLine = endLine
        self.edge = edge
        self.confidence = confidence
        self.depth = depth
        self.isTest = isTest
        self.sourceLabel = sourceLabel
        self.targetLabel = targetLabel
        self.isOutgoing = isOutgoing
    }
}

package struct ImpactFate: Equatable, Sendable {
    package let dependency: ImpactDependency
    package let question: String

    package init(dependency: ImpactDependency, question: String) {
        self.dependency = dependency
        self.question = question
    }
}

/// Questions remain useful when the index has not located a seed or relation:
/// absence of graph evidence must never become a claim of no dependencies.
package struct ImpactReport: Equatable, Sendable {
    package let triggers: [String]
    package let affected: [CodeSymbol]
    package let dependents: [ImpactDependency]
    package let fates: [ImpactFate]
    package let order: [String]
    package let questions: [String]
    package let refs: [TaskReference]
    package var depthLimit: Int = 2
    package var relationLimit: Int = 12

    // Only analyzer templates can be translated. Manually supplied questions,
    // instructions, reference notes and triggers must be preserved verbatim.
    package var usesAnalyzerPrompts = false

    package var isEmpty: Bool { dependents.isEmpty && questions.isEmpty }

    /// - Input: язык системной инструкции.
    /// - Output: ссылки с пояснениями на языке инструкции.
    /// - What: сохраняет пути, символы, диапазоны и переданные извне пояснения.
    /// - Dependencies: `ImpactAnalyzer.references`, `AppLanguage`.
    package func references(language: AppLanguage) -> [TaskReference] {
        guard usesAnalyzerPrompts, language != .russian else { return refs }
        return ImpactAnalyzer.references(for: dependents, seeds: affected, language: language)
    }

    /// - Input: язык системной инструкции, по умолчанию русский.
    /// - Output: секция контекста с обходом, кандидатами и вопросами.
    /// - What: локализует только шаблоны, сохраняя данные проекта и границы обхода.
    /// - Dependencies: `ContextSection`, `ImpactAnalyzer`, `AppLanguage`.
    package func section(language: AppLanguage = .russian) -> ContextSection {
        let russian = language == .russian
        let englishTemplates = usesAnalyzerPrompts && !russian
        var lines: [String] = []
        if !triggers.isEmpty {
            let markers = englishTemplates && triggers == [ImpactAnalyzer.refactorTrigger]
                ? "intent: refactor" : triggers.joined(separator: ", ")
            lines.append(russian
                ? "Признаки изменения в запросе: \(markers)."
                : "Change indicators in the request: \(markers).")
        }
        if russian {
            lines.append("Обход входящих и исходящих связей: глубина: \(depthLimit); лимит связей: \(relationLimit).")
            lines.append("Это ограниченный срез; полнота графа не гарантирована. За его границами продолжи поиск по коду и данным, прежде чем объявить работу завершённой.")
        } else {
            lines.append("Incoming and outgoing dependencies (depth: \(depthLimit), relation limit: \(relationLimit)).")
            lines.append("This traversal is bounded and the graph may be incomplete. Search the code and data beyond these limits before declaring the work complete.")
        }
        if affected.isEmpty {
            lines.append(russian
                ? "Ядро задачи не найдено в индексе — уточни символы поиском. Это не доказывает отсутствие зависимостей."
                : "The index found no core symbols for this task. Search for them directly. Missing index entries do not rule out dependencies.")
        } else {
            let candidates = affected.map {
                "\($0.path):\($0.startLine)-\($0.endLine) \($0.name)"
            }.joined(separator: "; ")
            lines.append(russian
                ? "Кандидаты ядра (релевантность нужно проверить): \(candidates)"
                : "Candidate core symbols (verify relevance): \(candidates)")
        }
        if dependents.isEmpty {
            lines.append(russian
                ? "Подтверждённых связей в выбранном срезе нет. Это не доказывает отсутствие зависимостей: проверь вызовы, чтение/запись состояния, привязки UI, конфигурацию и документацию поиском."
                : "The traversal found no confirmed connections. Dependencies may still exist. Search for calls, state reads and writes, UI bindings, configuration and documentation.")
        }
        lines.append("")
        lines.append(russian
            ? "Порядок работы, если запрос требует изменения кода:"
            : "If the request requires code changes, follow these steps.")
        let steps = englishTemplates ? ImpactAnalyzer.changeOrder(core: affected, language: language) : order
        lines += steps.map { "  \($0)" }
        if !fates.isEmpty {
            lines.append("")
            lines.append(russian ? "Связи и решение по каждой:" : "Decide what to do with each dependency.")
            for fate in fates {
                let dependency = fate.dependency
                let relation: String
                if !dependency.sourceLabel.isEmpty && !dependency.targetLabel.isEmpty {
                    relation = "\(dependency.sourceLabel) → \(dependency.targetLabel)"
                } else {
                    let location = dependency.startLine.map { ":\($0)" } ?? ""
                    relation = "\(dependency.path)\(location) \(dependency.name)"
                }
                let warning = russian
                    ? "heuristic; гипотеза — проверь по исходникам"
                    : "heuristic, verify this hypothesis against the source"
                let confidence = dependency.confidence == .heuristic ? warning : dependency.confidence.rawValue
                let question = englishTemplates ? ImpactAnalyzer.fateQuestion(language: language) : fate.question
                let depth = russian ? "глубина" : "depth"
                lines.append("  - \(relation) [\(dependency.edge.rawValue), \(confidence); \(depth) \(dependency.depth)]: \(question)")
            }
        }
        lines.append("")
        lines.append(russian
            ? "Вспомогательные вопросы (проверь доказательствами, не считай предположения фактами):"
            : "Review questions (verify assumptions with evidence before treating them as facts)")
        let review = englishTemplates ? ImpactAnalyzer.questions(for: dependents, language: language) : questions
        lines += review.map { "  - \($0)" }
        return ContextSection(title: ContextSection.impactTitle, body: lines.joined(separator: "\n"))
    }
}

/// The impact pass uses the same source extraction and relation builder as the
/// persisted code index; unresolved links never become context evidence.
package struct ImpactGraph: Equatable, Sendable {
    package let symbolsByID: [String: CodeSymbol]
    package let edges: [CodeEdge]

    package init(symbolsByID: [String: CodeSymbol], edges: [CodeEdge]) {
        self.symbolsByID = symbolsByID
        self.edges = edges
    }

    package static let empty = ImpactGraph(symbolsByID: [:], edges: [])

    /// - Input: извлечения по файлам.
    /// - Output: граф последствий.
    /// - What: собирает символы и рёбра из извлечений.
    /// - Dependencies: `CodeFileExtraction`, `CodeSymbol`, `ImpactGraph`.
    package static func build(extractions: [CodeFileExtraction]) -> ImpactGraph {
        var symbols: [String: CodeSymbol] = [:]
        for extraction in extractions {
            for symbol in extraction.symbols { symbols[symbol.id] = symbol }
        }
        return ImpactGraph(symbolsByID: symbols, edges: CodeGraphBuilder.build(files: extractions))
    }
}

package enum ImpactAnalyzer {
    /// These describe the request; they never gate the review itself.
    package static let changeMarkers: [String] = [
        "удал", "убер", "убра", "замен", "передел", "перенес", "перееха", "перемест",
        "отказ", "больше не", "не нужен", "не нужна", "не нужно", "устарел", "мёртв", "мертв",
        "remove", "delete", "replace", "migrate", "refactor", "deprecat", "drop ", "rename"
    ]
    package static let maxDepth = 3
    fileprivate static let refactorTrigger = "намерение: refactor"

    /// - Input: сообщение и интент.
    /// - Output: сработавшие маркеры изменения.
    /// - What: ищет changeMarkers в тексте, для refactor добавляет пометку.
    /// - Dependencies: `changeMarkers`, `LocalQueryIntent`.
    package static func triggers(message: String, intent: LocalQueryIntent? = nil) -> [String] {
        let lower = message.lowercased()
        var result = changeMarkers.filter { lower.contains($0) }
        if intent == .refactor, result.isEmpty { result.append(refactorTrigger) }
        return result
    }

    /// Every nonblank project request receives questions. A model's intent or
    /// a keyword can describe the review, but neither can suppress it.
    /// - Input: `message` — String, `seeds` — [CodeSymbol], `graph` — ImpactGraph, `intent` — LocalQueryIntent?, `depth` — Int, `maxDependents` — Int
    /// - Output: ImpactReport?
    /// - What: Every nonblank project request receives questions. A model's intent or a keyword can describe the review, but neither can suppress it.
    /// - Dependencies: `CodeSymbol`, `ImpactGraph`, `LocalQueryIntent`, `ImpactReport`, `CodeNode.file`, `ImpactDependency`
    package static func analyze(message: String,
                        seeds: [CodeSymbol],
                        graph: ImpactGraph,
                        intent: LocalQueryIntent? = nil,
                        depth: Int = 2,
                        maxDependents: Int = 12) -> ImpactReport? {
        guard !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var seedIDs = Set<String>()
        let affected = seeds.filter { seedIDs.insert($0.id).inserted }
        let hops = max(0, min(depth, maxDepth))
        let cap = max(0, maxDependents)
        // Import relations connect file nodes rather than function symbols.
        // Include each seed's file as a root without treating all declarations
        // in that file as callers or callees.
        var frontier: [String] = []
        var visited = Set<String>()
        for seed in affected {
            for id in [seed.id, CodeNode.file(seed.path)] where visited.insert(id).inserted {
                frontier.append(id)
            }
        }
        var found: [ImpactDependency] = []
        var seenRelations = Set<String>()
        var currentDepth = 0
        while currentDepth < hops, !frontier.isEmpty, found.count < cap {
            currentDepth += 1
            var next: [String] = []
            for nodeID in frontier {
                let relations = graph.edges.filter {
                    ($0.from == nodeID || $0.to == nodeID)
                        && $0.kind != .declares && $0.kind != .contains
                        && $0.confidence != .unresolved
                }.sorted(by: edgeOrder)
                for edge in relations {
                    let key = "\(edge.kind.rawValue)|\(edge.from)|\(edge.to)"
                    guard seenRelations.insert(key).inserted else { continue }
                    let otherID = edge.from == nodeID ? edge.to : edge.from
                    guard let other = node(otherID, graph: graph),
                          let source = node(edge.from, graph: graph),
                          let target = node(edge.to, graph: graph) else { continue }
                    found.append(ImpactDependency(
                        name: other.name, kind: other.kind, path: other.path,
                        startLine: other.startLine, endLine: other.endLine,
                        edge: edge.kind, confidence: edge.confidence, depth: currentDepth,
                        isTest: CodeIndexExtractor.isTestPath(other.path),
                        sourceLabel: source.label, targetLabel: target.label,
                        isOutgoing: edge.from == nodeID
                    ))
                    if visited.insert(otherID).inserted { next.append(otherID) }
                    if found.count >= cap { break }
                }
                if found.count >= cap { break }
            }
            frontier = next
        }
        let fates = found.map {
            ImpactFate(dependency: $0, question: fateQuestion(language: .russian))
        }
        return ImpactReport(
            triggers: triggers(message: message, intent: intent),
            affected: affected, dependents: found, fates: fates,
            order: changeOrder(core: affected), questions: questions(for: found),
            refs: references(for: found, seeds: affected),
            depthLimit: hops, relationLimit: cap, usesAnalyzerPrompts: true
        )
    }

    /// - Input: язык системной инструкции.
    /// - Output: требование принять решение по одной связи.
    /// - What: требует обоснования по исходникам и проверки потребителей перед удалением.
    /// - Dependencies: `AppLanguage`.
    fileprivate static func fateQuestion(language: AppLanguage) -> String {
        language == .russian
            ? "обновить / удалить / оставить — реши явно и обоснуй исходниками; удаляй только после проверки всех потребителей"
            : "Choose whether to update, remove or keep this dependency. Cite the source and check every consumer before removing it."
    }

    /// - Input: `core` — ключевые символы, `language` — язык инструкции.
    /// - Output: пошаговый чеклист изменения кода.
    /// - What: формирует порядок работ с учётом имён символов.
    /// - Dependencies: `CodeSymbol`, `AppLanguage`.
    package static func changeOrder(core: [CodeSymbol], language: AppLanguage = .russian) -> [String] {
        if language != .russian {
            let names = core.isEmpty ? "the mechanism you identified" : core.map(\.name).joined(separator: ", ")
            return [
                "1. Write a test for the requested behavior and its effects on consumers. Run it and record the failure.",
                "2. Clarify the contract and compatibility requirements for inputs, outputs, state, storage and data migration.",
                "3. Update \(names) according to the new contract and test.",
                "4. Follow every incoming and outgoing connection. Check callers and callees and decide what to update, remove or keep.",
                "5. Review the UI, settings, legacy parameters and dead code. Remove an item only after checking that no consumer still needs it.",
                "6. Get the tests passing, run regression checks across the affected chain and update the documentation. State what remains unverified."
            ]
        }
        let names = core.isEmpty ? "найденный механизм" : core.map(\.name).joined(separator: ", ")
        return [
            "1. Сначала тест на требуемое поведение и последствия для потребителей; выполни его и зафиксируй красный результат.",
            "2. Уточни контракт и совместимость: входы, выходы, состояние, хранение и миграцию данных.",
            "3. Измени ядро: \(names), опираясь на новый контракт и тест.",
            "4. Пройди каждую входящую и исходящую связь; проверь вызывающий код и вызываемые функции, реши: обновить / удалить / оставить.",
            "5. Проверь UI/настройки, старые параметры и мёртвый код; удаляй только то, чья ненужность подтверждена по всем потребителям.",
            "6. Получи зелёные тесты, выполни регрессию затронутой цепочки и обнови документацию; отдельно назови непроверенные границы."
        ]
    }

    /// - Input: `dependents` — зависимые узлы, `language` — язык инструкции.
    /// - Output: вопросы для анализа последствий.
    /// - What: собирает вопросы о контракте, связях и хранилищах.
    /// - Dependencies: `ImpactDependency`, `AppLanguage`.
    package static func questions(for dependents: [ImpactDependency], language: AppLanguage = .russian) -> [String] {
        let russian = language == .russian
        var result = russian ? [
            "Нужны ли правки по запросу, или достаточно объяснения? Для вопроса об устройстве кода выполни анализ без изменения файлов.",
            "Как изменится контракт и что произойдёт с вызывающим кодом и вызываемыми функциями по всей цепочке? Какие связи требуют обновления, удаления или сохранения?",
            "Проведи поиск ссылок в UI и настройках, включая чтение/запись состояния и привязки, которые граф вызовов может не видеть. Если путь хранения или выбор папки теряет смысл, остались ли экспорт, кэш, резервное копирование или другие потребители? Пока это не доказано, не объявляй настройку ненужной.",
            "Нужны ли миграция сохранённых настроек/данных, очистка старого формата, совместимость API и изменение обработки ошибок?",
            "Какие тесты докажут новое поведение и отсутствие регрессий во всей затронутой цепочке? Какую документацию, примеры и подсказки нужно обновить?"
        ] : [
            "Does the request call for edits or just an explanation? If the user asks how the code works, analyze it without changing files.",
            "How will the contract change? How will this affect callers and callees along the entire chain? Which connections should you update, remove or keep?",
            "Search the UI and settings for references, including state reads, writes and bindings the call graph may miss. If a storage path or folder picker seems obsolete, do exports, caches, backups or other consumers still use it? Verify this before declaring a setting unnecessary.",
            "Should you migrate saved settings or data, clean up an old format, preserve API compatibility or change error handling?",
            "Which tests will demonstrate the new behavior and detect regressions across the affected chain? Which documentation, examples and hints need updates?"
        ]
        let uiPaths = uniquePaths(dependents.filter {
            let path = $0.path.lowercased()
            return path.contains("view") || path.contains("ui/") || path.contains("setting") || $0.name.lowercased().hasSuffix("view")
        })
        if !uiPaths.isEmpty {
            let prompt = russian
                ? "Какие разделы UI/настроек связаны с механизмом и сохраняют смысл? Проверь конкретные файлы: "
                : "Which parts of the UI and settings still serve a purpose for this mechanism? Check "
            result.append(prompt + uiPaths.joined(separator: ", "))
        }
        let testPaths = uniquePaths(dependents.filter(\.isTest))
        if !testPaths.isEmpty {
            let prompt = russian
                ? "Какие существующие тесты нужно дополнить перед правками? Проверь: "
                : "Which existing tests should you extend before editing the code? Check "
            result.append(prompt + testPaths.joined(separator: ", "))
        }
        if dependents.contains(where: { $0.kind == "var" }) {
            result.append(russian
                ? "Кто ещё читает или пишет это состояние? Проверь каждое чтение и каждую запись."
                : "Who else reads or writes this state? Check each read and write.")
        }
        return result
    }

    /// Keep a same-file caller's symbol: the seed's materialized block may not
    /// contain it. Only an exact seed symbol/range is already represented.
    /// - Input: зависимости, исходные символы, лимит ссылок и язык пояснений.
    /// - Output: [TaskReference]
    /// - What: Keep a same-file caller's symbol: the seed's materialized block may not contain it. Only an exact seed symbol/range is already represented.
    /// - Dependencies: `ImpactDependency`, `CodeSymbol`, `TaskReference`, `AppLanguage`
    package static func references(for dependents: [ImpactDependency],
                           seeds: [CodeSymbol],
                           limit: Int = 8,
                           language: AppLanguage = .russian) -> [TaskReference] {
        guard limit > 0 else { return [] }
        let label = language == .russian ? "зависимость" : "dependency"
        var result: [TaskReference] = []
        var seen = Set<String>()
        for dependency in dependents {
            if seeds.contains(where: {
                $0.path == dependency.path && $0.name == dependency.name
                    && $0.startLine == dependency.startLine && $0.endLine == dependency.endLine
            }) { continue }
            let key = "\(dependency.path)|\(dependency.name)|\(dependency.startLine ?? 0)|\(dependency.endLine ?? 0)"
            guard seen.insert(key).inserted else { continue }
            result.append(TaskReference(
                path: dependency.path, symbol: dependency.kind == "file" ? nil : dependency.name,
                startLine: dependency.kind == "file" ? 1 : dependency.startLine,
                endLine: dependency.endLine, why: "\(label): \(dependency.edge.rawValue), \(dependency.confidence.rawValue)"
            ))
            if result.count >= limit { break }
        }
        return result
    }

    /// Refresh first: a snapshot read before indexing is empty on the first
    /// send and stale on later sends. Semantic terms widen, never replace,
    /// the user's deterministic query.
    /// - Input: `projectPath` — String, `message` — String, `query` — String, `records` — [FileIndexRecord], `intent` — LocalQueryIntent?, `semanticTerms` — [String], `depth` — Int, `maxDependents` — Int
    /// - Output: ImpactReport?
    /// - What: Refresh first: a snapshot read before indexing is empty on the first send and stale on later sends. Semantic terms widen, never replace, the user's deterministic query.
    /// - Dependencies: `FileIndexRecord`, `LocalQueryIntent`, `ImpactReport`, `CodeIndexStore.open`, `CodeIndexService.ensureIndexed`, `FileManager.default`
    package static func report(projectPath: String,
                       message: String,
                       query: String,
                       records: [FileIndexRecord],
                       intent: LocalQueryIntent? = nil,
                       semanticTerms: [String] = [],
                       depth: Int = 2,
                       maxDependents: Int = 12) throws -> ImpactReport? {
        guard !projectPath.isEmpty,
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let store = try CodeIndexStore.open(projectPath: projectPath)
        // Live API audit 2026-11-04: re-indexing the entire project on every
        // turn made `context-preview` take ~20 s just here (and the planner's
        // graph call another ~20 s). The store is maintained by the FSEvents
        // watcher / explicit ensureIndexed; a read-only impact analysis only
        // needs a first build when the store is completely empty.
        if (try? store.counts().symbols == 0) == true {
            _ = try CodeIndexService.ensureIndexed(projectPath: projectPath, records: records)
        }
        return try storedReport(store: store, projectPath: projectPath, message: message, query: query,
                                intent: intent, semanticTerms: semanticTerms, depth: depth,
                                maxDependents: maxDependents, removeMissing: true)
    }

    /// - Input: one admitted project scope, its own database and the actual impact query.
    /// - Output: analysis of the existing graph or nil when it has not been indexed.
    /// - What: outgoing context does not initialize, rebuild or prune any graph tables.
    /// - Dependencies: DatabaseManager.existingDirectContextCodeIndex and shared graph projection.
    package static func reportFromExistingGraph(scope: OrdinaryStoredHistoryScope, database: DatabaseManager,
                                                projectPath: String, message: String, query: String,
                                                intent: LocalQueryIntent?, semanticTerms: [String]) throws -> ImpactReport? {
        guard scope.owner.storedDirectory.utf8.elementsEqual(projectPath.utf8),
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let store = try database.existingDirectContextCodeIndex(scope) else { return nil }
        return try storedReport(store: store, projectPath: projectPath, message: message, query: query,
                                intent: intent, semanticTerms: semanticTerms, depth: 2, maxDependents: 12,
                                removeMissing: false)
    }

    /// - Input: an existing graph reader, query, limits and explicit maintenance policy.
    /// - Output: analysis from current files only.
    /// - What: read the same graph projection in both routes; only legacy maintenance may prune.
    /// - Dependencies: CodeIndexStore, active graph filtering and analyze.
    private static func storedReport(store: CodeIndexStore, projectPath: String, message: String, query: String,
                                     intent: LocalQueryIntent?, semanticTerms: [String], depth: Int,
                                     maxDependents: Int, removeMissing: Bool) throws -> ImpactReport? {
        // Reuse the persisted graph instead of decoding every extraction and
        // rebuilding all edges. On myCoder that second build alone took tens
        // of seconds per preview (live audit 2026-11-11); the edges are built
        // once by `ensureIndexed`, where writes happen. Unresolved links are
        // not persisted, which matches this pass's rule that they are never
        // evidence.
        let symbols = try store.allActiveSymbols()
        let symbolsByID = Dictionary(symbols.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Stale rows keep their old edges until the file is indexed again.
        // Those edges describe previous content, so they are not evidence:
        // only files whose status is active may appear in an impact report.
        // Symbol endpoints outside `symbolsByID` are stale by construction;
        // file endpoints need the explicit active-path check.
        let activeStates = try store.fileStates().values.filter { !$0.isStale }
        let root = URL(fileURLWithPath: projectPath)
        /// - Input: `path`.
        /// - Output: true, если файл существует на диске.
        /// - What: резолвит относительный путь от `root`.
        /// - Dependencies: `root`, `FileManager`.
        func onDisk(_ path: String) -> Bool {
            let full = path.hasPrefix("/") ? path : root.appendingPathComponent(path).path
            return FileManager.default.fileExists(atPath: full)
        }
        // Файл могли удалить мимо приложения (книга, п. 1.6): запись без файла
        // на диске не улика и вычищается из индекса.
        if removeMissing {
            let missing = activeStates.map(\.path).filter { !onDisk($0) }
            if !missing.isEmpty { try? store.remove(paths: missing) } // best-effort: obsolete graph rows are already excluded.
        }
        let activeFiles = Set(activeStates.map(\.path).filter(onDisk))
        let edges = try store.allEdges().filter {
            Self.isActiveNode($0.from, symbolsByID: symbolsByID, activeFiles: activeFiles)
                && Self.isActiveNode($0.to, symbolsByID: symbolsByID, activeFiles: activeFiles)
        }
        let graph = ImpactGraph(symbolsByID: symbolsByID, edges: edges)
        let searchQuery = ([query] + semanticTerms).joined(separator: " ")
        let seeds = try store.search(query: searchQuery, limit: 6)
            .filter { activeFiles.contains($0.path) }
        return analyze(message: message, seeds: seeds, graph: graph, intent: intent, depth: depth, maxDependents: maxDependents)
    }

    private struct GraphNode {
        package let name: String
        package let kind: String
        package let path: String
        package let startLine: Int?
        package let endLine: Int?
        package var label: String {
            guard let startLine, let endLine else { return "\(path) \(name)" }
            return "\(path):\(startLine)-\(endLine) \(name)"
        }
    }

    /// Edges may outlive a file's active row. A symbol node is current only
    /// when its symbol is in the active set; a file node is current only when
    /// its path is active. Anything else is stale and never becomes evidence.
    /// - Input: `id` — String, `symbolsByID` — [String: CodeSymbol], `activeFiles` — Set<String>
    /// - Output: Bool
    /// - What: Edges may outlive a file's active row. A symbol node is current only when its symbol is in the active set; a file node is current only when its path is active. Anything else is stale and never becomes evidence.
    /// - Dependencies: `CodeSymbol`, `CodeNode.filePath`
    private static func isActiveNode(_ id: String,
                                     symbolsByID: [String: CodeSymbol],
                                     activeFiles: Set<String>) -> Bool {
        if symbolsByID[id] != nil { return true }
        guard let path = CodeNode.filePath(of: id) else { return false }
        return activeFiles.contains(path)
    }

    /// - Input: id и граф.
    /// - Output: узел графа или nil.
    /// - What: ищет символ по id и строит GraphNode.
    /// - Dependencies: `ImpactGraph`, `GraphNode`.
    private static func node(_ id: String, graph: ImpactGraph) -> GraphNode? {
        if let symbol = graph.symbolsByID[id] {
            return GraphNode(name: symbol.name, kind: symbol.kind, path: symbol.path,
                             startLine: symbol.startLine, endLine: symbol.endLine)
        }
        if let path = CodeNode.filePath(of: id) {
            return GraphNode(name: (path as NSString).lastPathComponent, kind: "file", path: path,
                             startLine: nil, endLine: nil)
        }
        return nil
    }

    /// - Input: два ребра.
    /// - Output: true, если left должен идти раньше.
    /// - What: сортирует по confidence, виду, from и to.
    /// - Dependencies: `CodeEdge`.
    private static func edgeOrder(_ left: CodeEdge, _ right: CodeEdge) -> Bool {
        if left.confidence.rank != right.confidence.rank { return left.confidence.rank > right.confidence.rank }
        if left.kind.rawValue != right.kind.rawValue { return left.kind.rawValue < right.kind.rawValue }
        if left.from != right.from { return left.from < right.from }
        return left.to < right.to
    }

    /// - Input: зависимости.
    /// - Output: уникальные пути в порядке появления.
    /// - What: фильтрует дубли.
    /// - Dependencies: `ImpactDependency`.
    private static func uniquePaths(_ dependencies: [ImpactDependency]) -> [String] {
        var result: [String] = []
        for dependency in dependencies where !result.contains(dependency.path) { result.append(dependency.path) }
        return result
    }
}
