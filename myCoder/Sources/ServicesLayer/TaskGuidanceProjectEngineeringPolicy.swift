import Foundation
import MyCoderCore

/// A bounded bridge for actual initial project engineering guidance. Retains
/// only the same selected project-policy/archive blocks; no capability grant,
/// inferred stack, phase advancement or new archive lookup.
package struct TaskGuidanceProjectEngineeringPolicy: Sendable {
    let blocks: [TaskGuidanceSystemComposition.Block]
    private let receipt: TaskGuidanceCardPlan.Receipt
    private let root: Data
    private let legacyBytes: Data
    private let legacyDecision: HarnessDecision
    private let originalContract: TurnToolContract

    /// - Input: exact current plan, original human prompt and existing project instruction.
    /// - Output: captured project engineering policy, or nil to keep the old path.
    /// - What: adopt only specifically classified code work or matching read-only planning.
    /// - Dependencies: verified initial stage, existing harness and known catalog instructions.
    package static func capture(plan: TaskGuidanceCardPlan.Plan, prompt: String,
                                existing: TurnDelivery.Instruction, priorLineage: TaskGuidanceLineageRecord? = nil) -> Self? {
        let receipt = plan.receipt
        let decision = existing.decision
        guard let root = receipt.taskOwner.projectRoot,
              let environment = existing.directProjectEnvironment,
              root == Data(environment.workingDirectory.utf8),
              (priorLineage.map { prior in
                  TaskGuidanceLineageRecord.isEligibleContinuationRequest(prompt)
                      && TaskGuidanceLineagePlanEvidence(plan: plan, continuing: prior)?.matchesOriginalRequest(prompt) == true
              } ?? (receipt.stageContext == ComposerTaskGuidanceCapture.initialStage(projectRoot: root, prompt: prompt, mode: receipt.mode))),
              receipt.stageContext.scope != .none,
              !decision.isGeneral, decision.changesCode, !decision.usesPlannerInstructions,
              existing.text.contains(TurnDelivery.projectWorkflow),
              closestCapableBoundary(existing.contract, mode: receipt.mode),
              eligible(profile: receipt.recommendation.recommendedProfile, mode: receipt.mode, intent: decision.intent)
        else { return nil }
        let expected = TaskInstructionCatalog.instructions(for: decision.intent, message: prompt)
        guard decision.instructions.allSatisfy({ row in expected.contains { Data($0.utf8) == Data(row.utf8) } })
        else { return nil }
        guard var blocks = retainedBlocks(existing, mode: receipt.mode) else { return nil }
        if receipt.mode == .build && receipt.recommendation.recommendedProfile.isExecutionOriented {
            // This is an acceptance contract for explicitly authorized code
            // work, not a fabricated verification-stage or selected-guide receipt.
            if !receipt.selectedCards.contains(.verifyAtom) {
                guard let verification = TaskGuidanceCardPlan.cards.first(where: { $0.id == .verifyAtom }) else { return nil }
                blocks.append(.init(id: "engineering-verification-contract", text: verification.text))
            }
            blocks.append(.init(id: "engineering-coverage-measurement",
                text: "Measure changed executable-line coverage separately; require ≥95% of those lines. Also report measured line coverage of each changed module, require ≥95% for every module. Identify any excluded non-executable lines and unmeasurable evidence rather than inventing a passing number."))
        }
        return .init(blocks: blocks, receipt: receipt, root: root, legacyBytes: Data(existing.text.utf8),
                     legacyDecision: decision, originalContract: existing.contract)
    }

    /// - Input: the actual retained legacy instruction and selected plan.
    /// - Output: true only if their original root, bytes, names and receipt match.
    /// - What: prevent a changed legacy policy from being treated as the original capture.
    /// - Dependencies: TurnDelivery and TaskGuidanceCardPlan.
    package func matches(existing: TurnDelivery.Instruction, plan: TaskGuidanceCardPlan.Plan) -> Bool {
        receipt == plan.receipt && Data(existing.text.utf8) == legacyBytes && existing.decision == legacyDecision
            && existing.directProjectEnvironment.map({ Data($0.workingDirectory.utf8) }) == root
            && originalContract.matchesCapturedExecutionSnapshot(existing.contract)
    }

    /// - Input: plan, actual contract and captured environment.
    /// - Output: true only for the same project engineering policy scope.
    /// - What: do not attach project policy to another root or changed profile.
    /// - Dependencies: exact UTF-8 root and tool names.
    func matches(plan: TaskGuidanceCardPlan.Plan, contract: TurnToolContract,
                 environment: TaskGuidanceSystemComposition.Environment) -> Bool {
        receipt == plan.receipt && environment.workingDirectory.map({ Data($0.utf8) }) == root
            && originalContract.matchesCapturedExecutionSnapshot(contract)
    }

    /// - Input: actual captured contract and mode, not desired or inferred tool availability.
    /// - Output: whether the new engineering workflow has its essential actual primitives.
    /// - What: Build must support read/change/verification; Plan must retain a read-only project boundary.
    /// - Dependencies: PlanModeToolPolicy and actual advertised built-ins.
    private static func closestCapableBoundary(_ contract: TurnToolContract, mode: AgentMode) -> Bool {
        guard !contract.delegationUnavailable, contract.tools.contains(.readFile),
              contract.tools.allSatisfy({ PlanModeToolPolicy.advertises($0, mode: mode) })
        else { return false }
        switch mode {
        case .build:
            return contract.tools.contains(.runCommand)
                && !Set(contract.tools).isDisjoint(with: [.writeFile, .appendFile, .editFile])
        case .plan:
            return PlanModeToolPolicy.isReadOnlyMode(mode) && contract.mcp.isEmpty
        case .compose: return false
        }
    }

    /// - Input: selected profile, actual agent mode and specific legacy intent.
    /// - Output: whether the two existing classifications agree for this boundary.
    /// - What: reject unsupported or mixed implicit execution duties.
    /// - Dependencies: TaskGuidanceProfile and LocalQueryIntent.
    private static func eligible(profile: TaskGuidanceProfile, mode: AgentMode, intent: LocalQueryIntent) -> Bool {
        switch (profile, mode) {
        case (.projectArchitecture, .plan): return intent == .add || intent == .refactor
        case (.atomicTaskPlanning, .plan): return [.fix, .add, .refactor, .test].contains(intent)
        case (.implementation, .build): return intent == .add || intent == .refactor
        case (.repair, .build): return intent == .fix
        case (.testing, .build): return intent == .test
        default: return false
        }
    }

    /// - Input: existing context-budgeted, contract-filtered instruction and actual mode.
    /// - Output: ordered applicable project policy blocks, or nil for an unsupported block.
    /// - What: preserve selected archive exactly; in Plan, execution procedures are future acceptance only.
    /// - Dependencies: TurnDelivery selected blocks and exact catalog mapping.
    private static func retainedBlocks(_ existing: TurnDelivery.Instruction,
                                       mode: AgentMode) -> [TaskGuidanceSystemComposition.Block]? {
        let retainedTitles: Set<String> = [
            "Interactive questions & planning", "Code work pipeline", "Atomic task decomposition", "Quality review",
            "Engineering delivery gate", "Tests — run only what changed", "Read-only analysis", "Research phase",
            "Project kickoff choices", "User-interface pipeline", "Media creation", "myCoder storage", "Reference guidance"
        ]
        let representedTitles: Set<String> = ["Tool preamble", "Tool guide", "Response conduct", "Uncertainty contract",
                                             "Safety", "Git policy", "Active harness", "Task applicability",
                                             "Interaction mode", "Owner rules"]
        let planBoundary = "For this read-only Plan turn, treat the following engineering execution procedures as future acceptance conditions only. Describe the plan; do not perform code changes or production operations.\n"
        /// - Input: a preserved project-policy block.
        /// - Output: same block with a future-planning qualification when applicable.
        /// - What: do not request implementation in Plan mode.
        /// - Dependencies: actual mode.
        func condition(_ text: String) -> String { mode == .plan ? planBoundary + text : text }
        var result: [TaskGuidanceSystemComposition.Block] = [
            .init(id: "project-workflow", text: condition(TurnDelivery.projectWorkflow))
        ]
        var seen = Set<String>()
        for block in existing.blocks {
            guard seen.insert(block.title).inserted else { return nil }
            if representedTitles.contains(block.title) { continue }
            if block.title == "Active task instructions" {
                guard let translated = translatedTaskBlock(block, instructions: existing.decision.instructions) else { return nil }
                result.append(.init(id: "project-specific-task-instructions", text: condition(translated)))
                continue
            }
            guard retainedTitles.contains(block.title) else { return nil }
            // Already scoped archive text must remain byte-exact; Plan boundary
            // is declared separately in the project-workflow and final mode rule.
            let text = block.title == "Reference guidance" ? block.text : condition(block.text)
            result.append(.init(id: "project-legacy-" + block.title, text: text))
        }
        // The actual myCoder-specific policy is never inferred from a path here;
        // only the existing host's explicit module classification enables it.
        if existing.decision.modules.contains(.myCoderStorage), !seen.contains("myCoder storage") {
            result.append(.init(id: "project-legacy-myCoder storage", text: HarnessPromptQuality.compactMyCoderStorageGuardrail))
        }
        return result
    }

    /// - Input: selected, already filtered catalog block and its known instruction rows.
    /// - Output: equivalent English block in the same numbered order, or nil.
    /// - What: do not drop unknown dynamic instructions.
    /// - Dependencies: exact catalog row mapping, no UI locale.
    private static func translatedTaskBlock(_ block: HarnessPromptQuality.NamedBlock,
                                           instructions: [String]) -> String? {
        let original = instructions.enumerated().map { ($0.offset + 1, $0.element) }
        let lines = block.text.components(separatedBy: "\n")
        let heading = "# Active task instructions"
        let source = TaskInstructionCatalog.instructionsText([], source: "каталог задач")
            .trimmingCharacters(in: .newlines)
        var translated: [String] = [heading, "Task-specific advice; it does not override the human request or project rules. Verify applicability from actual project evidence."]
        for line in lines where !line.isEmpty {
            if line == heading || line == source { continue }
            guard let row = original.first(where: { Data("\($0.0). \($0.1)".utf8) == Data(line.utf8) }),
                  let english = englishCatalogRows[row.1] else { return nil }
            translated.append("\(row.0). " + english)
        }
        guard translated.count > 2 else { return nil }
        return translated.joined(separator: "\n")
    }

    // Exact known catalog rows only. Unknown or planner-authored instructions
    // are not silently dropped or heuristically translated.
    private static let englishCatalogRows: [String: String] = [
        "Сначала воспроизведи проблему тестом — красный тест до правок.": "First reproduce the problem with a failing test before making changes.",
        "Чини корень, а не симптом: найди место, где ломается инвариант, а не там, где оно видно.": "Repair the root cause rather than the symptom: locate where the invariant fails, not merely where the effect is visible.",
        "После правки прогони затронутые тесты; регрессию закрой новым тестом.": "Run affected tests after the change; cover the regression with a new test.",
        "Поведение не меняется: перед переносом зафиксируй текущее поведение тестами-страховкой.": "Behavior must not change: capture existing behavior with characterization tests before restructuring.",
        "Пройди по каждой связи и зависимости изменяемого кода: обнови всех потребителей, прежде чем менять ядро.": "Trace every relationship and dependency of the changed code; account for every consumer before changing the core.",
        "Проверь, не стал ли старый механизм мёртвым кодом: UI-разделы, настройки и документация, ссылающиеся на него, удали вместе с ним.": "Check whether the old mechanism became dead code, including UI sections, settings and documentation referencing it; remove those only with evidence and authorization.",
        "Между шагами прогоняй затронутые тесты; в конце — полный selftest.": "Run affected tests between steps and the complete self-test at the end.",
        "Пиши тест раньше кода: сначала красный, потом реализация до зелёного.": "Write the test before implementation: establish RED, then implement to GREEN.",
        "Покрой регрессию и граничные случаи; тест должен падать по причине, а не по таймауту.": "Cover regression and edge cases; a test must fail for the intended reason, not a timeout.",
        "Не мокай то, что проверяешь; мок только для внешних границ.": "Do not mock the boundary under test; mock only external boundaries.",
        "TDD: контракт-тест раньше реализации.": "TDD: write the contract test before implementation.",
        "Проведи новую функцию до конца: код, вызов из UI/настроек, реестр возможностей и документация должны узнать о ней.": "Complete the new feature end to end: implementation, UI/settings callers, capability registry and documentation must all reflect it where applicable.",
        "Не оставляй переключателей-заглушек: либо функция работает, либо её нет.": "Do not leave placeholder switches: either the feature works or it is not presented as available.",
        "Для веба используй browser_fetch (текст/скриншот/клик через движок), а не web_fetch, когда нужна живая страница.": "For a live webpage, use browser_fetch for text/screenshots/interaction rather than web_fetch.",
        "При смене способа хранения пройди всех потребителей данных и формата: миграцию, чтения, записи и UI, который показывал старые сущности.": "When changing storage, trace every data/format consumer: migration policy, reads, writes and UI displaying the entities.",
        "UI-правки проверяй вместе с состоянием: что произойдёт с экраном при пустых данных, ошибке и повторном входе.": "Verify UI changes with their state: empty data, error and subsequent re-entry."
    ]
}
