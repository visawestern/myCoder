import Foundation

import MyCoderCore
import MyCoderStorage
/// Why context was (or was not) attached to a turn. The UI uses this to stay
/// quiet when there was simply nothing to collect instead of showing a failure
/// banner on every message.
package enum SendContextStatus: Equatable, Sendable {
    /// The feature is off, or the message is blank.
    case disabled
    /// The chat has no project, so there is no project context to collect.
    /// This is a normal state, never a failure.
    case projectless
    /// The compiler ran but nothing matched the request. The model receives
    /// the raw message; no evidence is invented and no error is claimed.
    case noEvidence
    /// A pack with citations/memories/ledger state was assembled.
    case compiled
    /// The project has an index but it could not be read, or it is empty.
    case failed
    /// The first prompt of a chat WITHOUT a project: there is genuinely
    /// nothing to collect yet. Normal state, no warning.
    case projectlessFirstTurn
    /// A project-less chat with history: the previous chat messages ARE the
    /// context (user directive 2026-10-30). Normal state, no warning.
    case chatContext
}

/// What the send path hands to the provider after context compilation.
package struct SendContextPreparation: Equatable, Sendable {
    /// Text sent to the model. The visible chat bubble always keeps the raw
    /// user message, so this may differ from what the user typed.
    package let modelText: String
    /// The pack that was assembled, when compilation ran.
    package let pack: CompiledContextPack?
    /// Visible reason when the context could not be assembled. Sending still
    /// proceeds — a compiler failure must never block the user.
    package let warning: String?
    /// Why the pack is (not) here. `noEvidence` and `projectless` are normal,
    /// so neither produces a warning banner.
    package let status: SendContextStatus
    package var onlyCurrentRequest = false

    package init(modelText: String, pack: CompiledContextPack? = nil, warning: String? = nil, status: SendContextStatus) {
        self.modelText = modelText
        self.pack = pack
        self.warning = warning
        self.status = status
    }
}

package enum SendContextPreparationLogic {

    /// - Input: сообщение, записи индекса, корень, флаг включённости, память, ledger;
    ///   `toolNames` — имена инструментов контракта хода для правил проекта и навыков.
    /// - Output: подготовка контекста отправки.
    /// - What: собирает контекст и предупреждения в зависимости от настроек.
    /// - Dependencies: `SendContextPreparation`, `FileIndexRecord`, `ProjectMemoryChunk`, `TaskLedger`.
    package static func prepare(message: String,
                        records: [FileIndexRecord],
                        projectPath: String,
                        isEnabled: Bool,
                        memories: [ProjectMemoryChunk] = [],
                        ledger: TaskLedger? = nil,
                        extraWarning: String? = nil,
                        localPlan: LocalQueryPlanResult? = nil,
                        board preparedBoard: ContextBoard? = nil,
                        priorTurns: [ChatHistoryBuilder.Turn] = [],
                        isPlanMode: Bool = false,
                        systemPrompt: String? = nil,
                        hasTaskInstructions: Bool = false,
                        toolNames: [String]? = nil,
                        skillsDirectory: URL? = nil,
                        impact: ImpactReport? = nil,
                        graphRead: TurnContextGraphRead = .maintenance,
                        runningBackgroundTasks: [BackgroundCommandTask] = [],
                        onStage: (@Sendable (ContextStageLogLogic.Stage) -> Void)? = nil,
                        budgetTokens: Int = TurnContextCompiler.defaultBudgetTokens,
                        fullWindowTokens: Int? = nil,
                        lspSection: ContextSection? = nil,
                        attachedFiles: [FileInfo] = [],
                        priorAttachedFiles: [FileInfo] = [],
                        focusFiles: [String] = [],
                        language: AppLanguage = .russian) -> SendContextPreparation {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        // Приложенные файлы читаются локально и идут в промпт целиком на
        // любом маршруте (даже без пака): file-part до OpenAI-compatible
        // провайдера не доходит, а excerpt'а из пака модели не хватало.
        // Файлы, приложенные в прошлых сообщениях чата, перечитываются с диска
        // каждый ход: модель видит их текущее содержимое (в т.ч. после своих
        // правок), а не устаревший снимок в истории.
        let attached = AttachedFilePromptLogic.read(files: attachedFiles,
                                                    priorFiles: priorAttachedFiles,
                                                    projectRoot: projectPath, language: language)
        let attachedText = AttachedFilePromptLogic.applying(attached.section, to: message, language: language)
        guard isEnabled, !trimmed.isEmpty else {
            return SendContextPreparation(modelText: attached.isEmpty ? message : attachedText,
                                          pack: nil,
                                          warning: combinedWarning(attached.warning, extraWarning),
                                          status: .disabled)
        }
        // An open project supplies evidence even before the first chat turn.
        // Plan mode is NOT an exception: a chat without a project has nothing
        // to collect on its first message, and the model must not receive a
        // fabricated pack (user directive 2026-11-13).
        if projectPath.isEmpty, priorTurns.isEmpty, let ledger, !ledger.isEmpty {
            let pack = PointMaterialPreparation.standalone(message: trimmed, ledger: ledger, systemPrompt: systemPrompt, language: language)
            let merged = attached.isEmpty ? pack : AttachedFilePromptLogic.applied(attached, to: pack)
            return SendContextPreparation(modelText: merged.text, pack: merged,
                                          warning: combinedWarning(attached.warning, extraWarning),
                                          status: .chatContext)
        }
        guard !projectPath.isEmpty || !priorTurns.isEmpty else {
            return SendContextPreparation(modelText: attached.isEmpty ? message : attachedText,
                                          pack: nil,
                                          warning: combinedWarning(attached.warning, extraWarning),
                                          status: .projectlessFirstTurn)
        }
        // A chat without a project: the previous chat messages are the only
        // context that exists. They are compiled into a chat-history pack.
        // Warning here fired on every message in "Без проекта" even though
        // nothing was wrong — the send is complete without project evidence.
        guard !projectPath.isEmpty else {
            if let pack = TurnContextCompiler.compileChatHistory(message: message, turns: priorTurns, systemPrompt: systemPrompt, language: language) {
                let merged = attached.isEmpty ? pack : AttachedFilePromptLogic.applied(attached, to: pack)
                return SendContextPreparation(modelText: merged.text, pack: merged,
                                              warning: combinedWarning(attached.warning, extraWarning),
                                              status: .chatContext)
            }
            return SendContextPreparation(modelText: attached.isEmpty ? message : attachedText,
                                          pack: nil,
                                          warning: combinedWarning(attached.warning, extraWarning),
                                          status: .projectless)
        }
        let board = preparedBoard ?? ContextBoardBuilder.build(projectPath: projectPath, records: records)
        // Plan item 9: when the model's FULL window is known, the evidence
        // budget is derived from it (full window − system prompt), so the
        // final packet never exceeds the window. Without it the legacy fixed
        // default budget applies.
        let effectiveBudget: Int
        if let fullWindowTokens {
            effectiveBudget = PointContextBudgetLogic.remainingForContent(
                fullLimit: fullWindowTokens,
                systemTokens: PointContextBudgetLogic.systemTokens(systemPrompt)
            )
        } else {
            effectiveBudget = budgetTokens
        }
        let compiled = TurnContextCompiler.compile(
            message: trimmed,
            board: board,
            projectRoot: projectPath,
            memories: memories,
            ledger: ledger,
            chatHistory: priorTurns,
            budgetTokens: effectiveBudget,
            localPlan: localPlan,
            systemPrompt: systemPrompt,
            hasTaskInstructions: hasTaskInstructions,
            toolNames: toolNames,
            skillsDirectory: skillsDirectory,
            records: records,
            impact: impact,
            graphRead: graphRead,
            runningBackgroundTasks: runningBackgroundTasks,
            lspSection: lspSection,
            focusFiles: ContextFocusFiles.boardPaths(focusFiles, board: board, projectRoot: projectPath),
            language: language, onStage: onStage
        )
        let pack = attached.isEmpty ? compiled : AttachedFilePromptLogic.applied(attached, to: compiled)
        // Keep the task history, project rules, model fallback and known gaps
        // even when no source file matched. Absence of code is visible in the pack.
        let hasEvidence = !pack.citations.isEmpty || !pack.memoryIDs.isEmpty || pack.ledgerSummary != nil
            || !attached.includedPaths.isEmpty
        var warning = combinedWarning(attached.warning, extraWarning)
        // Final full-window verification: request+system alone may exceed the
        // window (never truncated) — say so honestly instead of claiming fit.
        if let fullWindowTokens,
           !PointContextBudgetLogic.fits(
               fullLimit: fullWindowTokens,
               systemTokens: PointContextBudgetLogic.systemTokens(systemPrompt),
               contentTokens: ContextUsageLogic.estimateTokens(pack.text)
           ) {
            warning = combinedWarning(
                "Системная инструкция, запрос, точечный контекст и приложенные файлы превышают полное окно модели \(fullWindowTokens) токенов — отправлены целиком.",
                warning
            )
        }
        return SendContextPreparation(
            modelText: pack.text,
            pack: pack,
            warning: warning,
            status: hasEvidence ? .compiled : .noEvidence
        )
    }

    /// - Input: две строки предупреждений.
    /// - Output: объединённые непустые строки через перевод строки или nil.
    /// - What: склеивает предупреждения без пустых.
    /// - Dependencies: нет.
    private static func combinedWarning(_ first: String?, _ second: String?) -> String? {
        let parts = [first, second].compactMap { value -> String? in
            guard let value, !value.isEmpty else { return nil }
            return value
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    /// True when the model should receive the ledger instead of the raw prior
    /// turns. The ledger itself already lives in the pack text.
    /// - Input: `preparation` — SendContextPreparation, `priorTurnCount` — Int
    /// - Output: Bool
    /// - What: True when the model should receive the ledger instead of the raw prior turns. The ledger itself already lives in the pack text.
    /// - Dependencies: `SendContextPreparation`, `TaskLedgerPolicy.replacesRawHistory`
    package static func replacesRawHistory(_ preparation: SendContextPreparation,
                                   priorTurnCount: Int) -> Bool {
        preparation.onlyCurrentRequest || TaskLedgerPolicy.replacesRawHistory(
            summary: preparation.pack?.ledgerSummary,
            priorTurnCount: priorTurnCount
        )
    }

    /// The chat part that carries the pack behind the "Контекст" button.
    /// Empty when no pack was built, so a plain message stays a plain message.
    /// The audit text (system instruction + context + request) is stored, not
    /// the wire text, so the viewer shows the whole payload the model saw.
    /// - Input: `preparation` — SendContextPreparation
    /// - Output: [MessagePartContent]
    /// - What: The chat part that carries the pack behind the "Контекст" button. Empty when no pack was built, so a plain message stays a plain message. The audit text (system instruction + context + request) is stored, not the wire text, so the viewer shows the whole payload the model saw.
    /// - Dependencies: `SendContextPreparation`, `MessagePartContent`
    package static func contextParts(_ preparation: SendContextPreparation, enrichedText: String? = nil) -> [MessagePartContent] {
        guard let pack = preparation.pack else { return [] }
        if let enrichedText, !enrichedText.isEmpty {
            let system = pack.systemPrompt ?? ""
            let audit = system.isEmpty ? enrichedText
                : CompiledContextPack.join(system: system, text: enrichedText, language: pack.language)
            return [.compiledContext(audit)]
        }
        return pack.auditText.isEmpty ? [] : [.compiledContext(pack.auditText)]
    }

    /// Same as `prepare`, off the main thread: ranking and reading files are
    /// synchronous disk work and must not freeze the composer. The caller owns
    /// the "compiling" state so the UI can show it.
    /// - Input: `message` — String, `records` — [FileIndexRecord], `projectPath` — String, `isEnabled` — Bool, `memories` — [ProjectMemoryChunk], `ledger` — TaskLedger?, `extraWarning` — String?, `localPlan` — LocalQueryPlanResult?, `board` — ContextBoard?, `priorTurns` — [ChatHistoryBuilder.Turn], `isPlanMode` — Bool, `systemPrompt` — String?
    /// - Output: нет
    /// - What: Same as `prepare`, off the main thread: ranking and reading files are synchronous disk work and must not freeze the composer. The caller owns the "compiling" state so the UI can show it.
    /// - Dependencies: `FileIndexRecord`, `ProjectMemoryChunk`, `TaskLedger`, `LocalQueryPlanResult`, `ContextBoard`, `ChatHistoryBuilder`
    package static func prepareAsync(message: String,
                            records: [FileIndexRecord],
                            projectPath: String,
                            isEnabled: Bool,
                            memories: [ProjectMemoryChunk] = [],
                            ledger: TaskLedger? = nil,
                            extraWarning: String? = nil,
                            localPlan: LocalQueryPlanResult? = nil,
                            board: ContextBoard? = nil,
                            priorTurns: [ChatHistoryBuilder.Turn] = [],
                            isPlanMode: Bool = false,
                            systemPrompt: String? = nil,
                            hasTaskInstructions: Bool = false,
                            toolNames: [String]? = nil,
                            skillsDirectory: URL? = nil,
                            impact: ImpactReport? = nil,
                            graphRead: TurnContextGraphRead = .maintenance,
                            runningBackgroundTasks: [BackgroundCommandTask] = [],
                            onStage: (@Sendable (ContextStageLogLogic.Stage) -> Void)? = nil,
                            budgetTokens: Int = TurnContextCompiler.defaultBudgetTokens,
                            fullWindowTokens: Int? = nil,
                            lspSection: ContextSection? = nil,
                            attachedFiles: [FileInfo] = [],
                            priorAttachedFiles: [FileInfo] = [],
                            focusFiles: [String] = [],
                            language: AppLanguage = .russian) async -> SendContextPreparation {
        await Task.detached(priority: .userInitiated) {
            prepare(
                message: message,
                records: records,
                projectPath: projectPath,
                isEnabled: isEnabled,
                memories: memories,
                ledger: ledger,
                extraWarning: extraWarning,
                localPlan: localPlan,
                board: board,
                priorTurns: priorTurns,
                isPlanMode: isPlanMode,
                systemPrompt: systemPrompt,
                hasTaskInstructions: hasTaskInstructions,
                toolNames: toolNames,
                skillsDirectory: skillsDirectory,
                impact: impact,
                graphRead: graphRead,
                runningBackgroundTasks: runningBackgroundTasks,
                onStage: onStage,
                budgetTokens: budgetTokens,
                fullWindowTokens: fullWindowTokens,
                lspSection: lspSection,
                attachedFiles: attachedFiles,
                priorAttachedFiles: priorAttachedFiles,
                focusFiles: focusFiles, language: language
            )
        }.value
    }

    /// Human-readable summary of what context compilation did (or why it did
    /// nothing). Shown in the "Контекст" sheet so the user never sees an
    /// empty window: either the collected pack's contents, or an honest
    /// reason (first turn, project-less chat, no evidence, error, disabled).
    /// - Input: `preparation` — SendContextPreparation
    /// - Output: String
    /// - What: Human-readable summary of what context compilation did (or why it did nothing). Shown in the "Контекст" sheet so the user never sees an empty window: either the collected pack's contents, or an honest reason (first turn, project-less chat, no evidence, error, disabled).
    /// - Dependencies: `SendContextPreparation`, `AttachedFilePromptLogic.sectionTitle`
    package static func summary(_ preparation: SendContextPreparation) -> String {
        switch preparation.status {
        case .compiled:
            guard let pack = preparation.pack else {
                return "Собран точечный контекст."
            }
            var facts: [String] = []
            if !pack.manifest.included.isEmpty {
                facts.append("файлов: \(pack.manifest.included.count)")
            }
            if !pack.memoryIDs.isEmpty {
                facts.append("память: \(pack.memoryIDs.count)")
            }
            if pack.sections.contains(where: { $0.title == AttachedFilePromptLogic.sectionTitle }) {
                facts.append("приложенные файлы")
            }
            if let ledger = pack.ledgerSummary, !ledger.isEmpty {
                facts.append("состояние задачи")
            }
            if facts.isEmpty {
                facts.append("\(pack.text.utf8.count) Б")
            }
            return "Собран точечный контекст: " + facts.joined(separator: ", ")
        case .chatContext:
            return "Проект не открыт — контекст собран из истории чата."
        case .projectlessFirstTurn:
            return "Первый промпт в чате — контекст не собирался (правило: ещё нечего собирать)."
        case .projectless:
            return "Чат без проекта — точечного проектного контекста нет."
        case .noEvidence:
            return "Совпадений в коде не найдено — отправлены доступные инструкции, история и пробелы контекста."
        case .failed:
            return preparation.warning ?? "Ошибка сборки контекста."
        case .disabled:
            return "Точечный контекст выключен."
        }
    }
}
