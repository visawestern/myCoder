import Foundation

import MyCoderCore
import MyCoderStorage
// MARK: - Pack


/// Assembles the context for one user message: plan → candidates → real code
/// blocks → budget → pack. Deterministic by construction (no model, no dates).
package enum TurnContextCompiler {

    /// File-read budget for one context pack, in tokens. Raised to 128k per
    /// the user directive (2026-11-08) so a real codebase's relevant files
    /// fit; 6k dropped most candidates on a project with many hits.
    package static let defaultBudgetTokens = 128_000
    /// How many ranked files may enter the pack before the budget applies.
    package static let defaultMaxFiles = 8
    /// Rough but stable: four bytes per token. Only used for budgeting, never
    /// shown as a billing number.
    package static let bytesPerToken = 4

    /// - Input: запрос, доска кандидатов, корень проекта и опциональные
    ///   источники (память, леджер, история, план, скиллы, impact, LSP, фокус,
    ///   проверки файла/размера, стадия журнала); `toolNames` — инструменты
    ///   контракта хода для правил проекта и навыков (nil — без проекции).
    /// - Output: собранный пакет контекста с секциями, цитатами и манифестом.
    /// - What: ранжирует кандидатов, отбрасывает устаревшие записи индекса,
    ///   материализует блоки кода, укладывает в бюджет и честно перечисляет
    ///   пробелы и выброшенное.
    /// - Dependencies: `ContextQueryPlanner`, `CandidateRanker`,
    ///   `ContextMaterializer`, `render`.
    package static func compile(message: String,
                        board: ContextBoard,
                        projectRoot: String,
                        memories: [ProjectMemoryChunk] = [],
                        ledger: TaskLedger? = nil,
                        chatHistory: [ChatHistoryBuilder.Turn] = [],
                        budgetTokens: Int = defaultBudgetTokens,
                        maxFiles: Int = defaultMaxFiles,
                        localPlan: LocalQueryPlanResult? = nil,
                        systemPrompt: String? = nil,
                        hasTaskInstructions: Bool = false,
                        toolNames: [String]? = nil,
                        skillsDirectory: URL? = nil,
                        records: [FileIndexRecord]? = nil,
                        impact: ImpactReport? = nil,
                        runningBackgroundTasks: [BackgroundCommandTask] = [],
                        lspSection: ContextSection? = nil,
                        focusFiles: [String] = [],
                        /// Проверка существования файла (в тестах подменяется).
                        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                        /// Размер файла на диске (nil — не прочитать).
                        fileSize: (String) -> Int? = { path in
                            do {
                                let attributes = try FileManager.default.attributesOfItem(atPath: path)
                                return (attributes[.size] as? NSNumber)?.intValue
                            } catch {
                                return nil
                            }
                        },
                        onStage: (@Sendable (ContextStageLogLogic.Stage) -> Void)? = nil) -> CompiledContextPack {
        let deterministic = ContextQueryPlanner.plan(for: message)
        let plan = merged(deterministic, with: localPlan?.plan)
        // Фокусный запрос вместо склейки всего текста хода: на goal-промпте
        // склейка давала 200+ мусорных терминов и топила ранжирование графа
        // и файлов (owner 2026-12-08).
        let boundedQuery = PointContextQueryLogic.bounded(message: message, plan: plan)
        let query = boundedQuery.searchText
        // Индекс мог сохранить файлы, удалённые с диска (книга, п. 1.6):
        // кандидат без реального файла в контекст не попадает.
        let projectURL = URL(fileURLWithPath: projectRoot)
        /// - Input: `path`.
        /// - Output: абсолютный путь относительно `projectURL`, если он относительный.
        /// - What: оставляет абсолютные пути как есть.
        /// - Dependencies: `projectURL`.
        func resolved(_ path: String) -> String {
            path.hasPrefix("/") ? path : projectURL.appendingPathComponent(path).path
        }
        var candidates = CandidateRanker.rank(
            board: board,
            query: query,
            limit: board.entries.count,
            budgetBytes: Int.max
        )
        // Explicit/validated file selections must survive lexical ranking.
        for path in plan.files.reversed() {
            guard let entry = board.entries.first(where: { $0.path == path }) else { continue }
            candidates.removeAll { $0.path == path }
            candidates.insert(ContextCandidate(path: path, language: entry.language, score: 1000,
                                               lastModified: entry.lastModified, estimatedBytes: entry.size,
                                               matchedSymbols: entry.symbols.filter { plan.symbols.contains($0.name) }), at: 0)
        }
        // Один файл — один кандидат. Доска может прийти с повторами путей
        // (несколько источников), и без этого файл занимал два слота.
        var seenCandidatePaths = Set<String>()
        var liveCandidates: [ContextCandidate] = []
        for candidate in candidates where seenCandidatePaths.insert(candidate.path).inserted {
            guard fileExists(resolved(candidate.path)) else { continue }
            liveCandidates.append(candidate)
            if liveCandidates.count >= max(1, maxFiles) { break }
        }
        candidates = liveCandidates
        // Файлы, с которыми чат работал последними, — после точных
        // кандидатов и сверх их лимита: на «продолжай» лексика пуста, а
        // удалённой модели не нужно заново искать то, что она только что
        // правила (оркестрация, 2026-12-15). Пути уже в форме доски.
        for path in focusFiles.prefix(ContextFocusFiles.maxFiles)
        where !candidates.contains(where: { $0.path == path }) {
            guard let entry = board.entries.first(where: { $0.path == path }),
                  fileExists(resolved(path)) else { continue }
            candidates.append(ContextCandidate(path: path, language: entry.language, score: 0,
                                               lastModified: entry.lastModified, estimatedBytes: entry.size,
                                               matchedSymbols: []))
        }
        // При удалении одного из концов связи старые подписи и вопросы
        // тоже нельзя подставлять. Следующий запрос построит свежий отчёт.
        let impact = impact.flatMap { report -> ImpactReport? in
            let paths = report.affected.map(\.path) + report.dependents.map(\.path)
                + report.fates.map { $0.dependency.path } + report.refs.map(\.path)
            return paths.allSatisfy { fileExists(resolved($0)) } ? report : nil
        }
        // A path the user typed explicitly always comes first.
        let explicit = Set(plan.files)
        if !explicit.isEmpty {
            candidates.sort {
                let left = explicit.contains($0.path) ? 1 : 0
                let right = explicit.contains($1.path) ? 1 : 0
                if left != right { return left > right }
                return $0.score > $1.score
            }
        }

        let budgetBytes = max(0, budgetTokens * bytesPerToken)
        // The request is never shortened: the model must see every word the
        // user typed. The budget applies to the evidence around it.
        let request = message.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [ContextSection] = [
            ContextSection(title: "Запрос", body: request)
        ]
        // The plan that steered retrieval is stated in one line. On fallback
        // the reason is shown instead of silently pretending the local model
        // planned the turn.
        if let localPlan {
            sections.append(ContextSection(
                title: "План запроса",
                body: livePlanTraceText(localPlan) { fileExists(resolved($0)) }
            ))
        }
        // The chat itself is context: prior turns are part of what the model
        // needs for a coherent next step (user directive 2026-10-30 — later
        // prompts in a chat use the studied data AND the chat history).
        if !chatHistory.isEmpty {
            sections.append(historySection(chatHistory))
        }
        var citations: [ContextCitation] = []
        var unknowns: [String] = []
        var included: [String] = []
        var dropped: [DroppedSource] = []
        // Файлы, которые НЕ удалось прочитать (путь + причина) — секция «Чтение файлов».
        var readFailures: [DroppedSource] = []

        // Task state comes before evidence: the model must know what is being
        // built and what was already decided before reading code.
        // Сводка без путей к файлам, которых уже нет на диске (п. 1.6).
        let ledgerSummary = ledger.map { liveLedgerSummary($0) { fileExists(resolved($0)) } }
        if let ledgerSummary, !ledgerSummary.isEmpty {
            sections.append(ContextSection(title: "Состояние задачи", body: ledgerSummary))
        }

        // Durable facts the user wrote with /remember. They are ranked against
        // the same query as the code, and each line keeps its source, so a
        // stale memory can be traced back and removed. Tags the planner
        // recognised widen the memory query without inventing facts.
        var memoryQuery = boundedQuery.searchText
        if let tags = localPlan?.plan?.memoryTags, !tags.isEmpty {
            memoryQuery += " " + tags.joined(separator: " ")
        }
        // Одинаковые факты памяти не должны повторяться в пакете.
        var seenMemoryTexts = Set<String>()
        let relevantMemories = ProjectMemoryRanker.rank(memories, query: memoryQuery, limit: 5)
            .filter { seenMemoryTexts.insert(ContextDeduplication.normalize($0.text)).inserted }
        let memoryIDs = relevantMemories.map(\.id)
        if !relevantMemories.isEmpty {
            let lines = relevantMemories.map { chunk -> String in
                let source: String
                if let messageID = chunk.sourceMessageID, !messageID.isEmpty {
                    source = "сообщение \(messageID)"
                } else {
                    source = "id \(chunk.id)"
                }
                return "- [\(chunk.kind)] \(chunk.text) (источник: \(source))"
            }
            sections.append(ContextSection(title: "Память проекта", body: lines.joined(separator: "\n")))
        }

        // Работающие фоновые терминалы сессии — модель видит, что уже
        // крутится, и не запускает дубль (owner 14.12).
        if let runningBody = BackgroundCommandLogic.runningTerminalsSection(
            tasks: runningBackgroundTasks) {
            sections.append(ContextSection(title: "Фоновые терминалы", body: runningBody))
        }

        // The project's own rules and the skill matching this request. Both
        // are read from disk and filtered by the user's words, so an unrelated
        // skill or a missing AGENTS.md adds nothing.
        onStage?(.skills)
        let evidenceQuery = boundedQuery.searchText
        if let rules = TurnEvidence.projectInstructions(projectPath: projectRoot) {
            sections.append(scopedToTurnTools(rules, toolNames: toolNames))
        }
        let skillSections: [ContextSection]
        if let selected = localPlan?.plan?.skills {
            skillSections = TurnEvidence.selectedSkills(ids: selected, directory: skillsDirectory)
        } else {
            skillSections = TurnEvidence.matchingSkills(query: evidenceQuery, skillsDirectory: skillsDirectory)
        }
        sections.append(contentsOf: skillSections.map { scopedToTurnTools($0, toolNames: toolNames) })
        if let criteria = localPlan?.plan?.acceptance, !criteria.isEmpty {
            sections.append(ContextSection(title: acceptanceSectionTitle, body:
                criteria.map { "- " + $0 }.joined(separator: "\n")))
        }
        if let questions = localPlan?.plan?.questions, !questions.isEmpty {
            sections.append(ContextSection(title: "Вопросы внутренней модели", body:
                "Гипотезы для проверки по коду, не готовые выводы:\n" + questions.map { "- " + $0 }.joined(separator: "\n")))
        }
        // Owner design 2026-11-04: every task turn carries "how to work"
        // instructions picked by the prompt. The internal model's own
        // instructions win; when the planner fell back (no model assigned /
        // no answer) the deterministic catalog keeps the floor — marked by
        // source so the viewer stays honest about who picked them.
        let modelInstructions = localPlan?.plan?.instructions ?? []
        let instructions: [String]
        let instructionSource: String
        if !modelInstructions.isEmpty {
            instructions = modelInstructions
            instructionSource = "внутренней модели"
        } else {
            let catalogIntent = localPlan?.plan?.intent ?? TaskInstructionCatalog.intent(for: message)
            instructions = TaskInstructionCatalog.instructions(for: catalogIntent, message: message)
            instructionSource = "каталог задач"
        }
        let instructionsText = TaskInstructionCatalog.instructionsText(instructions, source: instructionSource)
        // Инструкции, уже ушедшие в system prompt («Active task instructions»),
        // в пакет второй раз не кладутся: раньше секция добавлялась и тут же
        // выбрасывалась дедупликацией, а шаг «Чтение файлов» горел
        // предупреждением «дубликат system prompt» (owner 2026-12-12).
        // TurnDelivery уже проверил инструкции по инструментам и бюджету.
        // Повторная вставка сырых строк планировщика обошла бы обе проверки.
        if !hasTaskInstructions, !instructions.isEmpty,
           !ContextDeduplication.isCoveredBySystemPrompt(instructionsText, systemPrompt: systemPrompt) {
            sections.append(ContextSection(title: "Инструкции задачи", body: instructionsText))
        }
        // Real graph evidence: symbols plus their edges. The flat board knows
        // names but no relations, so this is the only place a caller sees what
        // calls what. A failure degrades to a stated gap, never a crash.
        if let records, !records.isEmpty {
            onStage?(.graph)
            do {
                let graph = try TurnEvidence.graph(
                    projectPath: projectRoot,
                    query: query,
                    records: records,
                    focusTerms: candidates.flatMap { $0.matchedSymbols.map(\.name) }
                        + candidates.map(\.path)
                )
                if !graph.body.isEmpty {
                    sections.append(graph)
                }
            } catch {
                unknowns.append("граф кода недоступен: \(error.localizedDescription)")
            }
        }

        // Harness questions about dependencies (user directive 2026-11-03):
        // a structural change is not one function — the model must walk every
        // reverse edge and decide its fate. The section is only present when
        // the analyzer really found edges; an empty report never renders.
        if let impact {
            onStage?(.impact)
            if !impact.isEmpty { sections.append(impact.section()) }
        }

        if candidates.isEmpty {
            unknowns.append("в индексе проекта нет файлов, подходящих под запрос")
        }

        onStage?(.files)
        for candidate in candidates {
            guard let ref = reference(for: candidate, plan: plan) else {
                dropped.append(DroppedSource(path: candidate.path, reason: "не найден подходящий символ"))
                continue
            }
            let block: String
            do {
                // Только для точных ссылок: whole-file и так читает файл целиком.
                if (ref.startLine != nil || ref.symbol != nil),
                   let stale = Self.staleIndexReason(
                    for: candidate, projectRoot: projectRoot, fileSize: fileSize) {
                    throw LocalCompilerError.materializationFailed(
                        path: candidate.path, reason: stale)
                }
                block = try ContextMaterializer.block(for: ref, projectRoot: projectRoot)
            } catch {
                // Точная ссылка не сработала — не теряем файл: показываем его
                // целиком с пометкой причины (запрос 2026-11-13). Успешный
                // fallback — НЕ пробел: файл ушёл в контекст.
                let detail = (error as? LocalCompilerError)?.errorDescription ?? error.localizedDescription
                if let fallback = fallbackBlock(
                    path: candidate.path,
                    projectRoot: projectRoot,
                    reason: "точная ссылка не сработала: \(detail) — показан весь файл"
                ) {
                    block = fallback
                } else {
                    readFailures.append(DroppedSource(path: candidate.path, reason: detail))
                    dropped.append(DroppedSource(path: candidate.path, reason: "файл не прочитан"))
                    continue
                }
            }

            let section = ContextSection(title: candidate.path, body: "````\n" + block + "\n````")
            let proposed = sections + [section]
            if render(sections: proposed, unknowns: unknowns, dropped: dropped).utf8.count > budgetBytes {
                dropped.append(DroppedSource(
                    path: candidate.path,
                    reason: "не влезает в бюджет \(budgetTokens) токенов"
                ))
                continue
            }
            sections.append(section)
            if let citation = citation(for: ref, block: block) {
                citations.append(citation)
            }
            included.append(candidate.path)
        }

        // Dependents' code is evidence too: the model must see the caller it
        // is deciding about with real lines, not only its name in the graph.
        // Same budget and same honesty rules as the primary candidates.
        if let impact, !impact.isEmpty {
            for ref in impact.refs {
                guard !citations.contains(where: { citation in
                    citation.path == ref.path && ((ref.symbol != nil && citation.symbol == ref.symbol)
                        || (ref.startLine.map { citation.startLine <= $0 } == true
                            && ref.endLine.map { citation.endLine >= $0 } == true))
                }) else { continue }
                let block: String
                do {
                    block = try ContextMaterializer.block(for: ref, projectRoot: projectRoot)
                } catch {
                    // Зависимость не читается по точной ссылке — весь файл с
                    // пометкой; успешный fallback не создаёт пробел.
                    let detail = error.localizedDescription
                    if let fallback = fallbackBlock(
                        path: ref.path,
                        projectRoot: projectRoot,
                        reason: "точная ссылка не сработала: \(detail) — показан весь файл"
                    ) {
                        block = fallback
                    } else {
                        readFailures.append(DroppedSource(path: ref.path, reason: detail))
                        dropped.append(DroppedSource(path: ref.path, reason: "зависимость не прочитана"))
                        continue
                    }
                }
                let section = ContextSection(title: "\(ref.path) — зависимость", body: "````\n" + block + "\n````")
                let proposed = sections + [section]
                if render(sections: proposed, unknowns: unknowns, dropped: dropped).utf8.count > budgetBytes {
                    dropped.append(DroppedSource(
                        path: ref.path,
                        reason: "зависимость не влезает в бюджет \(budgetTokens) токенов"
                    ))
                    continue
                }
                sections.append(section)
                if !included.contains(ref.path) { included.append(ref.path) }
                if let citation = citation(for: ref, block: block) {
                    citations.append(citation)
                }
            }
        }

        // LSP facts (plan item 10): a separate, clearly-sourced section that
        // never duplicates the code blocks above. Absent facts = absent
        // section — the pack continues honestly without LSP.
        if let lspSection {
            sections.append(lspSection)
        }

        // Финальная дедупликация: одинаковые файлы (кандидат + зависимость),
        // точные повторы и смысловые дубли из истории/памяти, а также повторы
        // системной инструкции этого хода. Бюджет уже применён, поэтому
        // дедуп только уменьшает пакет.
        let deduped = ContextDeduplication.deduplicate(sections, systemPrompt: systemPrompt)
        sections = deduped.sections
        dropped.append(contentsOf: deduped.dropped)
        let keptPaths = Set(sections.compactMap { ContextDeduplication.filePath(in: $0) })
        var seenIncluded = Set<String>()
        included = included.filter { keptPaths.contains($0) && seenIncluded.insert($0).inserted }
        // Цитаты обязаны соответствовать блокам, которые реально остались в
        // пакете: после дедупликации фильтр по пути недостаточен (секция
        // «path — зависимость» могла быть выброшена, а её цитата имеет тот же
        // путь). Сверяем диапазон цитаты с заголовком сохранённого блока.
        let keptBlockHeaders = sections.compactMap { section -> String? in
            guard ContextDeduplication.filePath(in: section) != nil else { return nil }
            let lines = section.body.split(separator: "\n")
            guard lines.count >= 2, lines[1].hasPrefix("### ") else { return nil }
            return String(lines[1])
        }
        citations = citations.filter { citation in
            keptBlockHeaders.contains { header in
                header.hasPrefix("### \(citation.path):\(citation.startLine)-\(citation.endLine)")
            }
        }

        // Секция «Чтение файлов»: каждый файл, который НЕ удалось прочитать,
        // назван с причиной (директива 2026-11-13). Показывается в тексте
        // пакета и в спойлере контекста — не «Пробелы», а отдельный честный
        // блок про чтение.
        if !readFailures.isEmpty {
            let body = readFailures.map { "- \($0.path) — \($0.reason)" }
                .joined(separator: "\n")
            sections.append(ContextSection(title: "Чтение файлов", body: body))
        }

        // Never trim the request to fit the evidence budget: losing the user's
        // words is worse than exceeding it. If the request alone is bigger,
        // say so instead of cutting it.
        var text = render(sections: sections, unknowns: unknowns, dropped: dropped, detailedDrop: true)
        if text.utf8.count > budgetBytes {
            unknowns.append("запрос больше бюджета \(budgetTokens) токенов — отправлен целиком")
            text = render(sections: sections, unknowns: unknowns, dropped: dropped, detailedDrop: false)
        }

        return CompiledContextPack(
            sections: sections,
            citations: citations,
            unknowns: unknowns,
            manifest: ContextManifest(included: included, dropped: dropped, considered: candidates.count),
            estimatedTokens: (text.utf8.count + bytesPerToken - 1) / bytesPerToken,
            text: text,
            memoryIDs: memoryIDs,
            ledgerSummary: ledgerSummary,
            planStatus: localPlan?.status,
            systemPrompt: systemPrompt
        )
    }

    // MARK: - Local plan

    /// Deterministic terms come first, then whatever the local planner added.
    /// The model can only widen the query; it can never remove a term the
    /// user's own words produced.
    /// - Input: `base` — ContextQueryPlan, `hint` — LocalQueryPlan?
    /// - Output: ContextQueryPlan
    /// - What: Deterministic terms come first, then whatever the local planner added. The model can only widen the query; it can never remove a term the user's own words produced.
    /// - Dependencies: `ContextQueryPlan`, `LocalQueryPlan`
    package static func merged(_ base: ContextQueryPlan, with hint: LocalQueryPlan?) -> ContextQueryPlan {
        guard let hint else { return base }
        var terms = base.terms
        for term in hint.terms where !terms.contains(term) { terms.append(term) }
        var symbols = base.symbols
        for symbol in hint.symbols where !symbols.contains(symbol) { symbols.append(symbol) }
        var files = base.files
        for file in hint.files where !files.contains(file) { files.append(file) }
        return ContextQueryPlan(
            terms: terms,
            symbols: symbols,
            files: files,
            lineNumbers: base.lineNumbers
        )
    }

    /// One visible line: which model planned the turn, and what it added.
    /// The fallback case names the reason, so a degraded turn is never
    /// presented as a planned one.
    /// - Input: `result` — LocalQueryPlanResult
    /// - Output: String
    /// - What: One visible line: which model planned the turn, and what it added. The fallback case names the reason, so a degraded turn is never presented as a planned one.
    /// - Dependencies: `LocalQueryPlanResult`
    package static func planTraceText(_ result: LocalQueryPlanResult) -> String {
        switch result.status {
        case .local(let model):
            guard let plan = result.plan else { return "источник: \(model)" }
            var parts: [String] = [
                "источник: \(model)",
                "намерение: \(plan.intent.rawValue)"
            ]
            if !plan.files.isEmpty { parts.append("файлы: \(plan.files.joined(separator: ", "))") }
            if !plan.symbols.isEmpty { parts.append("символы: \(plan.symbols.joined(separator: ", "))") }
            if !plan.terms.isEmpty { parts.append("термины: \(plan.terms.joined(separator: ", "))") }
            if !plan.memoryTags.isEmpty { parts.append("теги памяти: \(plan.memoryTags.joined(separator: ", "))") }
            return parts.joined(separator: "; ")
        case .fallback(let reason):
            return "детерминированный план (локальный планировщик: \(reason))"
        }
    }

    // MARK: - Render

    /// Заголовок секции критериев приёмки: по нему приёмщик находит их в
    /// сохранённом аудите пака.
    package static let acceptanceSectionTitle = "Критерии приёмки"

    /// - Input: сохранённый аудит пака пользовательского хода.
    /// - Output: критерии приёмки из секции «Критерии приёмки» или [].
    /// - What: строки «- …» до следующего заголовка «## ».
    /// - Dependencies: `acceptanceSectionTitle`.
    package static func acceptanceCriteria(inAudit audit: String) -> [String] {
        guard let start = audit.range(of: "## \(acceptanceSectionTitle)\n") else { return [] }
        var criteria: [String] = []
        for line in audit[start.upperBound...].components(separatedBy: "\n") {
            if line.hasPrefix("## ") { break }
            if line.hasPrefix("- ") { criteria.append(String(line.dropFirst(2))) }
        }
        return criteria
    }

    /// Короткий контракт: что уже прочитано хостом и когда читать самому.
    package static let contextContract = """
    Блоки кода ниже хост прочитал с диска перед этим ходом; номера строк реальные. \
    Не перечитывай включённые строки инструментами — читай только то, чего нет в блоках \
    или что перечислено в «Не вошло», и файлы, которые ты сам изменил в этом ходе. \
    Если в «Критериях приёмки» есть пункты, ответ принимается только при выполнении каждого.
    """

    /// - Input: секции, неизвестные источники, выброшенные источники, флаг подробностей.
    /// - Output: собранный текст контекста.
    /// - What: склеивает секции и отдельно описывает неизвестные и выброшенные.
    /// - Dependencies: `ContextSection`, `DroppedSource`.
    package static func render(sections: [ContextSection],
                       unknowns: [String],
                       dropped: [DroppedSource],
                       detailedDrop: Bool = true) -> String {
        var parts: [String] = []
        var historyBody: String?
        // Контракт контекста для удалённой модели (оркестрация, 2026-12-15):
        // без него она не знала, что блоки кода — свежее чтение хоста с
        // реальными номерами строк, и по привычке перечитывала те же файлы.
        if sections.contains(where: { ContextDeduplication.filePath(in: $0) != nil || $0.title == AttachedFilePromptLogic.sectionTitle }) {
            parts.append("## Как читать этот контекст\n" + contextContract)
        }
        // Все секции, кроме «История чата» и «Запрос», идут в исходном
        // порядке; история переносится ближе к концу — сразу перед
        // «Запрос» (директива 2026-11-14).
        for section in sections where section.title != "Запрос" && section.title != "История чата" {
            parts.append("## \(section.title)\n\(section.body)")
        }
        if !unknowns.isEmpty {
            parts.append("## Пробелы\n" + unknowns.map { "- \($0)" }.joined(separator: "\n"))
        }
        if !dropped.isEmpty {
            if detailedDrop {
                parts.append("## Не вошло\n" + dropped.map { "- \($0.path) — \($0.reason)" }
                    .joined(separator: "\n"))
            } else {
                parts.append("## Не вошло\n- \(dropped.count) источников (полный список в манифесте)")
            }
        }
        if let history = sections.first(where: { $0.title == "История чата" }),
           !history.body.isEmpty {
            historyBody = history.body
        }
        if let historyBody {
            parts.append("## История чата\n\(historyBody)")
        }
        for section in sections where section.title == "Запрос" {
            parts.append("## \(section.title)\n\(section.body)")
        }
        return parts.joined(separator: "\n\n")
    }
}
