import Foundation

import MyCoderCore
import MyCoderStorage
/// Сборка условных модулей хода по `HarnessDecision`: какие блоки правил
/// уходят в этот запрос, в каком порядке и какого они размера.
extension HarnessPromptQuality {

    /// Именованный блок системной инструкции. Размер нужен журналу сборки
    /// контекста: зритель видит, из чего сложился промпт этого хода.
    package struct NamedBlock: Equatable {
        package let title: String
        package let text: String

        package init(title: String, text: String) {
            self.title = title
            self.text = text
        }

        /// - Input: нет.
        /// - Output: размер текста блока в байтах UTF-8.
        /// - Dependencies: нет.
        package var bytes: Int { text.utf8.count }
    }

    /// Условные блоки нативных маршрутов — полные тексты правил.
    ///
    /// - Input: решение хода, режим агента и размер модели.
    /// - Output: блоки в порядке следования в промпте.
    /// - What: правила кода (TDD, декомпозиция, качество, тесты) — только
    ///   когда ход разрешает правки; чек-лист — в Build и Plan; остальные
    ///   модули — по наличию в решении. Маленькой модели достаётся ядро и
    ///   один профиль задачи (книга, п. 1.7), большой — полный набор.
    /// - Dependencies: тексты модулей `HarnessPromptQuality`.
    package static func nativeBlocks(for decision: HarnessDecision,
                                     agentMode: AgentMode,
                                     size: PromptSizeClass = .large) -> [NamedBlock] {
        if size == .small {
            return smallBlocks(for: decision, native: true)
        }
        var blocks: [NamedBlock] = []
        if decision.changesCode {
            blocks.append(NamedBlock(title: "Code work pipeline", text: codeDiscipline))
            blocks.append(NamedBlock(title: "Atomic task decomposition", text: atomicTaskDecomposition))
            blocks.append(NamedBlock(title: "Quality review", text: qualityReview))
            blocks.append(NamedBlock(title: "Engineering delivery gate", text: deliveryGate))
            blocks.append(NamedBlock(title: "Tests — run only what changed", text: targetedTestingWorkflow))
            if agentMode == .build || agentMode == .plan {
                blocks.append(NamedBlock(title: "Plan/todo tools", text: todoWorkflow))
            }
        }
        if decision.modules.contains(.analysis) {
            blocks.append(NamedBlock(title: "Read-only analysis", text: readOnlyAnalysisWorkflow))
        }
        if decision.modules.contains(.research) {
            blocks.append(NamedBlock(title: "Research phase", text: researchPhase))
            blocks.append(NamedBlock(title: "Project kickoff choices", text: projectKickoffChoices))
        }
        if decision.modules.contains(.interface) {
            blocks.append(NamedBlock(title: "User-interface pipeline", text: interfaceDiscipline))
        }
        if decision.modules.contains(.media) {
            blocks.append(NamedBlock(title: "Media creation", text: mediaReferenceGuardrail))
        }
        if decision.modules.contains(.myCoderStorage) {
            blocks.append(NamedBlock(title: "myCoder storage", text: myCoderStorageGuardrail))
        }
        return blocks + taskInstructionBlocks(for: decision)
    }

    /// Условные блоки эмулированных web/OpenAI-маршрутов.
    ///
    /// - Input: решение хода и размер модели.
    /// - Output: блоки в порядке следования в промпте.
    /// - What: правила кода и качества — те же полные тексты, что в нативном
    ///   (качество важнее бюджетов вставки); остальное — компактные формы.
    ///   Порядок работы с чек-листом несёт `ToolInstructionGuide`, когда в
    ///   контракте хода есть инструменты чек-листа. Маленькой модели достаётся
    ///   ядро и один профиль задачи (книга, п. 1.7).
    /// - Dependencies: тексты модулей `HarnessPromptQuality`.
    package static func webBlocks(for decision: HarnessDecision,
                                  size: PromptSizeClass = .large) -> [NamedBlock] {
        if size == .small {
            return smallBlocks(for: decision, native: false)
        }
        var blocks: [NamedBlock] = []
        if decision.changesCode {
            blocks.append(NamedBlock(title: "Code work pipeline", text: codeDiscipline))
            blocks.append(NamedBlock(title: "Atomic task decomposition", text: atomicTaskDecomposition))
            blocks.append(NamedBlock(title: "Quality review", text: qualityReview))
            blocks.append(NamedBlock(title: "Engineering delivery gate", text: deliveryGate))
            blocks.append(NamedBlock(title: "Tests — run only what changed", text: targetedTestingWorkflow))
        }
        if decision.modules.contains(.analysis) {
            blocks.append(NamedBlock(title: "Read-only analysis", text: readOnlyAnalysisWorkflow))
        }
        if decision.modules.contains(.research) {
            blocks.append(NamedBlock(title: "Research phase", text: compactResearchPhase))
            blocks.append(NamedBlock(title: "Project kickoff choices", text: compactProjectKickoffChoices))
        }
        if decision.modules.contains(.interface) {
            blocks.append(NamedBlock(title: "User-interface pipeline", text: interfaceDiscipline))
        }
        if decision.modules.contains(.media) {
            blocks.append(NamedBlock(title: "Media creation", text: compactMediaReferenceGuardrail))
        }
        if decision.modules.contains(.myCoderStorage) {
            blocks.append(NamedBlock(title: "myCoder storage", text: compactMyCoderStorageGuardrail))
        }
        return blocks + taskInstructionBlocks(for: decision)
    }

    /// Минимальный набор правил маленькой модели: ядро и один профиль задачи.
    ///
    /// - Input: решение хода и маршрут (нативный или web).
    /// - Output: один-два блока правил плюс инструкции задачи.
    /// - What: профиль выбирается по интенту (исследование, ревью/объяснение,
    ///   правка кода), прочие модули опускаются (книга, п. 1.7).
    /// - Dependencies: `PromptTaskProfile`, тексты модулей.
    private static func smallBlocks(for decision: HarnessDecision, native: Bool) -> [NamedBlock] {
        let profile = PromptTaskProfile.from(intent: decision.intent)
        var blocks: [NamedBlock] = []
        switch profile {
        case .research:
            blocks.append(NamedBlock(title: "Research phase",
                                     text: native ? researchPhase : compactResearchPhase))
        case .review, .explain:
            blocks.append(NamedBlock(title: "Read-only analysis", text: readOnlyAnalysisWorkflow))
        case .createArtifact, .editCode, .other:
            if decision.changesCode {
                blocks.append(NamedBlock(title: "Code work pipeline", text: codeDiscipline))
                blocks.append(NamedBlock(title: "Tests — run only what changed", text: targetedTestingWorkflow))
            } else if profile != .other {
                blocks.append(NamedBlock(title: "Read-only analysis", text: readOnlyAnalysisWorkflow))
            }
        }
        // Инструкции задачи (уже в бюджете 3 строк) обязательны: это ядро.
        return blocks + taskInstructionBlocks(for: decision)
    }

    /// Инструкции задачи — тот же текст, что в секции «Инструкции задачи»
    /// пакета контекста, поэтому дедупликация убирает повтор из пакета.
    ///
    /// - Input: решение хода.
    /// - Output: ноль или один блок.
    /// - What: инструкции в system prompt остаются и без point context — ход
    ///   самодостаточен.
    /// - Dependencies: `TaskInstructionCatalog.instructionsText`.
    private static func taskInstructionBlocks(for decision: HarnessDecision) -> [NamedBlock] {
        guard !decision.instructions.isEmpty else { return [] }
        return [NamedBlock(
            title: "Active task instructions",
            text: "# Active task instructions\n"
                + TaskInstructionCatalog.instructionsText(
                    decision.instructions, source: decision.instructionSource)
        )]
    }

    /// Заголовок активного harness: что хост выбрал для этого запроса и почему.
    ///
    /// - Input: решение хода; инструменты контракта; `native` — у маршрута
    ///   свои инструменты рантайма (true) или эмулированный контракт (false).
    /// - Output: блок `# Active harness: <intent>`.
    /// - What: перечисляет источник решения, модули и инструменты. На
    ///   нативном маршруте перечисление — предпочтение (схемы даёт рантайм),
    ///   на эмулированном — точный контракт хода.
    /// - Dependencies: `HarnessDecisionLogic.moduleLabels`.
    package static func activeHarnessBlock(_ decision: HarnessDecision,
                                   tools: [WebEmulatedTool], native: Bool) -> NamedBlock {
        let names = tools.map(\.rawValue).joined(separator: ", ")
        let who = decision.source == .planner ? "internal planner" : "task catalog"
        var lines = [
            "# Active harness: \(decision.intent.rawValue)",
            "- The host selected the workflow and tool catalog below for THIS request. They narrow the task workflow only; the user's safety and permission rules always apply.",
            "- Intent: \(decision.intent.rawValue), classified by the \(who)\(decision.isGeneral ? "; the request was not narrowed" : "").",
            "- Modules: \(HarnessDecisionLogic.moduleLabels(decision.modules))."
        ]
        if names.isEmpty {
            lines.append("- Tools in this turn's contract: none.")
        } else if native {
            lines.append("- Task-preferred native tools: \(names). The runtime supplies the real tool list and schemas; prefer these for this task.")
        } else {
            lines.append("- Tools in this turn's contract (\(tools.count)): \(names). Tools not listed here are not part of this turn's contract.")
        }
        lines.append("- Reason: \(decision.reason)")
        return NamedBlock(title: "Active harness", text: lines.joined(separator: "\n"))
    }
}
