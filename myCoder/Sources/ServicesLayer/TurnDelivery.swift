import Foundation

import MyCoderCore
import MyCoderStorage
/// Text-only transports carry the same per-turn instruction as role-based APIs.
///
/// Каждая отправка собирает самодостаточный harness под конкретный запрос
/// (owner design 2026-12-04): стабильное ядро плюс условные модули и
/// инструменты из `HarnessDecision`. На прошлые сообщения расчёта нет — чего
/// нет в этом ходе, модель не увидит.
package enum TurnDelivery {
    package static let projectWorkflow = "Project workflow: inspect contracts and graph dependencies; write a failing test first; update the mechanism, callers, UI/settings, persistence and tests; remove obsolete flows only with evidence; verify behavior and state remaining gaps."

    /// Готовая инструкция хода: текст для модели и разметка для зрителя контекста.
    /// Typed evidence from the already performed direct project prompt preparation.
    package struct DirectProjectEnvironment: Equatable {
        package let workingDirectory: String
        package let isGitRepository: Bool
    }

    package struct Instruction {
        package let text: String
        package let decision: HarnessDecision
        /// Блоки в порядке следования: имя, текст и размер.
        package let blocks: [HarnessPromptQuality.NamedBlock]
        package let contract: TurnToolContract
        package let directProjectEnvironment: DirectProjectEnvironment?
        package var contractLine: String { contract.consoleLines.joined(separator: " · ") }

        package init(text: String, decision: HarnessDecision,
                     blocks: [HarnessPromptQuality.NamedBlock], contract: TurnToolContract,
                     directProjectEnvironment: DirectProjectEnvironment? = nil) {
            self.text = text
            self.decision = decision
            self.blocks = blocks
            self.contract = contract
            self.directProjectEnvironment = directProjectEnvironment
        }
    }

    /// Как поступить с архивом фрагментов для этого хода (для тестов).
    package enum ArchiveInjection {
        /// Боевой путь: архив окружения (nil-выбор, если импорт не удался).
        case automatic(PromptArchiveService)
        /// Не подмешивать.
        case disabled
        /// Подложить готовый выбор (проверка сборки промпта без БД).
        case selection(PromptArchiveSelector.Selection)
    }

    /// Собирает системную инструкцию хода.
    ///
    /// - Input: `route` — транспорт; `userRules` — правила провайдера и
    ///   параметры модели; `projectRoot`/`isProject` — проект; `agentMode` —
    ///   Build/Plan/Compose; `profile` — необязательная верхняя граница
    ///   инструментов; `homeDirectory` — откуда читать явно настроенные MCP;
    ///   `message` и `localPlan` — запрос и план внутренней модели, по которым
    ///   выбирается harness; `harness` — готовое решение (иначе считается
    ///   здесь); `previousRequest` — прошлый запрос чата для «продолжай»;
    ///   `isMyCoderProject` — nil значит «определить по маркерам репозитория»;
    ///   `isGoalTurn` — ход внутри автономной цели (определяет набор
    ///   подмешиваемых фрагментов); `archive` — как подмешивать архив.
    /// - Output: `Instruction` с полным текстом и разбивкой на блоки.
    /// - What: решение о harness одно для всех маршрутов; goal-ходы
    ///   получают code-инструменты до профильной верхней границы. Эмулированные
    ///   маршруты получают компактное ядро и контракты инструментов,
    ///   нативные — полное ядро и свой контракт рантайма. Правила проекта
    ///   (`projectWorkflow`) уходят только ходам с правками кода. Архив
    ///   фрагментов добавляет блок «Reference guidance» по решению выбора
    ///   (белый список + бюджет), только когда есть что добавить.
    /// - Dependencies: `TaskInstructionCatalog.harness`, `HarnessPromptQuality`,
    ///   `WebToolProtocolEmulator.systemPreamble`, `ToolInstructionGuide.build`,
    ///   `ToolCatalogSnapshot`, `PlanModeToolPolicy`, `PlanModePromptBuilder`,
    ///   `AgentResourcesLoader`, `GitRepository`, `PromptArchiveService`.
    package static func build(route: SendRoute, userRules: String, projectRoot: String,
                      isProject: Bool, agentMode: AgentMode,
                      profile: HarnessProfile? = nil,
                      contextLimitTokens: Int = 0,
                      forceAllTools: Bool = false,
                      interactionMode: PromptInteractionMode = .askWhenUncertain,
                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                      message: String = "",
                      localPlan: LocalQueryPlanResult? = nil,
                      harness: HarnessDecision? = nil,
                      previousRequest: String? = nil,
                      isMyCoderProject: Bool? = nil,
                      isGoalTurn: Bool = false,
                      archive: ArchiveInjection = .disabled,
                      mcpTools: [MCPToolDescriptor] = [],
                      mcpUnavailable: [String] = [],
                      contextMode: ContextMode? = nil,
                      capturedMCPBindings: [CapturedTurnToolAdmission.MCPBinding]? = nil,
                      verifiedStageTransition: TaskGuidanceExplicitStageTransition? = nil) -> Instruction {
        // The captured context mode and workspace, not a lazy history window,
        // decide whether this is an ordinary chat without a selected project.
        let conversationFirst: Bool
        if case .openAICompatible = route {
            conversationFirst = contextMode == .normal && !isProject && !isGoalTurn
        } else {
            conversationFirst = false
        }
        let inMyCoder = !conversationFirst && (isMyCoderProject
            ?? TaskInstructionCatalog.isMyCoderRepository(projectRoot: projectRoot))
        let baseDecision = harness ?? TaskInstructionCatalog.harness(
            message: message, localPlan: localPlan,
            previousRequest: previousRequest, isMyCoderProject: inMyCoder,
            verifiedStageTransition: agentMode == .plan ? verifiedStageTransition : nil)
        // Бюджет промпта по размеру модели (книга, п. 1.7): маленькой модели —
        // ядро и один профиль, большой — полный набор строк-процедур.
        let sizeClass = PromptSizeClass.from(contextLimitTokens: contextLimitTokens)
        let plannerUnavailable: Bool
        if case .fallback = localPlan?.status { plannerUnavailable = true } else { plannerUnavailable = false }
        let contract = TurnToolContract(
            decision: baseDecision, message: message, route: route, agentMode: agentMode,
            profile: profile, size: sizeClass, goal: isGoalTurn, all: forceAllTools,
            plannerUnavailable: plannerUnavailable, mcpTools: mcpTools,
            capturedMCPBindings: capturedMCPBindings)
        let tools = contract.tools
        let supported = baseDecision.instructions.filter {
            HarnessDecisionLogic.missingTools(requiredBy: [$0], tools: tools).isEmpty
        }
        let decision = HarnessDecision(
            intent: baseDecision.intent, profile: baseDecision.profile, modules: baseDecision.modules,
            instructions: PromptRuleBudgetLogic.bounded(supported, size: sizeClass),
            usesPlannerInstructions: baseDecision.usesPlannerInstructions,
            source: baseDecision.source, reason: baseDecision.reason,
            isGeneral: baseDecision.isGeneral, tools: tools)
        let rules = isProject && (decision.changesCode || tools.contains(.writeFile)) ? projectWorkflow : ""
        let mcpServerIDs = AgentResourcesLoader.loadMCPServers(homeDirectory: homeDirectory)
            .filter(\.isEnabled).map(\.id)

        var parts: [NamedBlock]
        let directProjectEnvironment: DirectProjectEnvironment?
        switch route {
        case .openAICompatible:
            let isGitRepository = !conversationFirst && (try? GitRepository.repositoryRoot(for: projectRoot)) != nil // best-effort: an unreadable or absent repository provides no positive Git evidence.
            directProjectEnvironment = isProject
                ? .init(workingDirectory: projectRoot, isGitRepository: isGitRepository) : nil
            // Keep the direct text-tool preamble compact for smaller API models.
            parts = [NamedBlock(title: "Tool preamble", text: WebToolProtocolEmulator.systemPreamble(
                tools: tools, userSystemPrompt: rules, projectRoot: projectRoot,
                isGitRepo: isGitRepository,
                conversationFirst: conversationFirst))]
            parts.append(NamedBlock(title: "Tool guide", text: ToolInstructionGuide.build(
                tools: tools, agentMode: agentMode,
                skillIDs: [], mcpServerIDs: mcpServerIDs,
                mcpTools: contract.mcp, mcpUnavailable: mcpUnavailable,
                size: sizeClass)))
            parts.append(NamedBlock(title: "Response conduct", text: interactionMode.conductLine))
            parts.append(NamedBlock(title: "Uncertainty contract",
                                    text: HarnessPromptQuality.compactUncertaintyGuidance(for: interactionMode)))
            parts.append(NamedBlock(title: "Safety", text: HarnessPromptQuality.compactSafetyGuardrail))
            if sizeClass != .small || tools.contains(.gitCommit) || tools.contains(.gitPush) {
                parts.append(NamedBlock(title: "Git policy", text: HarnessPromptQuality.compactGitGuardrail))
            }
            if sizeClass != .small {
                // Маленькой модели хватает строки режима взаимодействия ниже.
                parts.append(NamedBlock(title: "Interactive questions & planning",
                                        text: HarnessPromptQuality.compactInteractiveQuestionsGuardrail))
            }
            if sizeClass != .small {
                parts.append(HarnessPromptQuality.activeHarnessBlock(
                    decision, tools: tools, native: false))
            }
            if conversationFirst {
                parts.append(NamedBlock(title: "Task applicability", text:
                    "The tool catalog and procedure blocks are capabilities and conditional task guidance, not a new task. Use code, plan, test or research workflows only for an established task that needs them. Ordinary conversation does not need TDD, a task checklist or exploratory tools. If a previous task is established in the dialogue, continue from its actual state instead of restarting it. These instructions do not change tool permissions."))
            }
            parts.append(contentsOf: HarnessPromptQuality.webBlocks(for: decision, size: sizeClass))
        default:
            directProjectEnvironment = nil
            // Blended: OpenCode-style collaboration core + Claude Code evidence
            // discipline, on top of the native tool contract.
            parts = [
                NamedBlock(title: "Collaboration core", text: HarnessPromptQuality.collaborationCore),
                NamedBlock(title: "Problem solving", text: HarnessPromptQuality.humanProblemSolvingGuidance),
                NamedBlock(title: "Interactive questions & planning",
                           text: HarnessPromptQuality.interactiveQuestionsGuardrail)
            ]
            if sizeClass != .small {
                parts.append(HarnessPromptQuality.activeHarnessBlock(
                    decision, tools: tools, native: true))
            }
            parts.append(contentsOf: HarnessPromptQuality.nativeBlocks(
                for: decision, agentMode: agentMode, size: sizeClass))
            parts.append(NamedBlock(title: "Native tool contract", text: """
            The runtime provides native tools and their argument schemas. Use the native tool interface; textual tool fences are not executed by this transport.
            Never claim a tool ran or a file changed before you see its result.
            Only claim actions after their tool results. Respect tool permissions and report evidence and remaining gaps.
            cwd: \(projectRoot)
            """))
            parts.append(NamedBlock(title: "Catalog", text: ToolCatalogSnapshot(
                tools: [], agentMode: agentMode,
                skillIDs: [], mcpServerIDs: mcpServerIDs
            ).text))
            if !rules.isEmpty {
                parts.append(NamedBlock(title: "Rules", text: rules))
            }
        }
        // Архив: только релевантные ходу фрагменты из белого списка,
        // с бюджетом; ход без подходящих ничего не получает.
        let trimmedPrevious = previousRequest?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let approvedStageSubject = agentMode == .plan && verifiedStageTransition != nil
            && TaskGuidanceExplicitStageTransition.recognize(message) == verifiedStageTransition
        let isContinuation = (TaskHarnessCues.isContinuation(message) || approvedStageSubject) && !trimmedPrevious.isEmpty
        let selection: PromptArchiveSelector.Selection?
        switch archive {
        case .automatic(let service):
            // Маленькой модели архивные фрагменты не отправляются: бюджет её
            // промпта уходит на ядро правил (книга, п. 1.7).
            selection = sizeClass == .small ? nil : service.selection(
                decision: decision, message: message,
                isContinuation: isContinuation, isGoalTurn: isGoalTurn,
                plannerPicks: localPlan?.plan?.fragments ?? [])
        case .disabled:
            selection = nil
        case .selection(let fixed):
            selection = fixed
        }
        if let selection {
            let reviewed = PromptArchiveSelector.render(selection)
            if !reviewed.isEmpty { parts.append(NamedBlock(title: "Reference guidance", text: reviewed)) }
        }
        // Режим взаимодействия (книга, п. 1.7): ровно один набор правил,
        // без противоречащих пар «спроси»/«автономно».
        parts = HarnessPromptQuality.applyingInteractionMode(interactionMode, to: parts)
        parts.append(NamedBlock(title: "Interaction mode", text: interactionMode.questionsRule))
        parts = contract.consistentBlocks(parts)
        // Правила владельца не являются шаблоном режима. Сохраняем их отдельно
        // от отбрасываемых строк хоста, применяя только ограничение контракта.
        if !userRules.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let block = NamedBlock(title: "Owner rules",
                                   text: TurnRulePrompt.scoped(userRules, allowed: contract.names))
            switch route {
            case .openAICompatible:
                parts.insert(block, at: 0)
            default:
                let index = parts.firstIndex { $0.title == "Reference guidance" } ?? parts.count - 1
                parts.insert(block, at: index)
            }
        }
        let base = parts.map(\.text).joined(separator: "\n\n")
        let text = PlanModePromptBuilder.resolve(
            agentMode: agentMode, baseSystemPrompt: base, tools: tools, conversationFirst: conversationFirst)
        return Instruction(text: text, decision: decision, blocks: parts,
                           contract: contract, directProjectEnvironment: directProjectEnvironment)
    }

    /// Текст системной инструкции хода — тот же результат, что `build`.
    ///
    /// - Input: параметры сборки, идентичные `build`.
    /// - Output: полный текст инструкции с напоминанием режима.
    /// - Dependencies: `build`.
    package static func systemInstruction(route: SendRoute, userRules: String, projectRoot: String,
                                  isProject: Bool, agentMode: AgentMode,
                                  profile: HarnessProfile? = nil,
                                  contextLimitTokens: Int = 0,
                                  interactionMode: PromptInteractionMode = .askWhenUncertain,
                                  homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  message: String = "",
                                  localPlan: LocalQueryPlanResult? = nil,
                                  harness: HarnessDecision? = nil,
                                  previousRequest: String? = nil,
                                  isMyCoderProject: Bool? = nil,
                                  isGoalTurn: Bool = false,
                                  archive: ArchiveInjection = .disabled,
                                  mcpTools: [MCPToolDescriptor] = [],
                                  mcpUnavailable: [String] = [],
                                  contextMode: ContextMode? = nil) -> String {
        build(route: route, userRules: userRules, projectRoot: projectRoot,
              isProject: isProject, agentMode: agentMode, profile: profile,
              contextLimitTokens: contextLimitTokens, interactionMode: interactionMode,
              homeDirectory: homeDirectory, message: message, localPlan: localPlan,
              harness: harness, previousRequest: previousRequest,
              isMyCoderProject: isMyCoderProject, isGoalTurn: isGoalTurn,
              archive: archive, mcpTools: mcpTools,
              mcpUnavailable: mcpUnavailable, contextMode: contextMode).text
    }

    /// Строка журнала сборки контекста: какой harness выбран и из каких блоков
    /// сложилась инструкция.
    ///
    /// - Input: собранная инструкция хода.
    /// - Output: первая строка — размер и harness, дальше — каждый блок с
    ///   размером в байтах.
    /// - What: зритель контекста видит выбор хоста (intent, профиль, модули,
    ///   источник) и стоимость каждого блока без чтения всего промпта.
    /// - Dependencies: `HarnessDecision.summary`.
    package static func journalSummary(_ instruction: Instruction) -> String {
        var lines = ["Инструкция: \(instruction.text.utf8.count) Б · \(instruction.decision.summary)",
                     instruction.contractLine]
        for block in instruction.blocks {
            lines.append("· \(block.title): \(block.bytes) Б")
        }
        return lines.joined(separator: "\n")
    }

    /// - Input: system, context, request.
    /// - Output: полный payload промпта.
    /// - What: делегирует `TurnPresentation.payload`.
    /// - Dependencies: `TurnPresentation.payload`.
    package static func embedded(system: String, context: String, request: String) -> String {
        TurnPresentation.payload(system: system, context: context, request: request)
    }

    /// - Input: системная инструкция и текст модели.
    /// - Output: текст с системным блоком впереди или без него.
    /// - What: пустую system не добавляет.
    /// - Dependencies: нет.
    package static func withSystem(_ system: String, modelText: String, language: AppLanguage = .russian) -> String {
        guard !system.isEmpty else { return modelText }
        return CompiledContextPack.join(system: system, text: modelText, language: language)
    }

    private typealias NamedBlock = HarnessPromptQuality.NamedBlock
}
