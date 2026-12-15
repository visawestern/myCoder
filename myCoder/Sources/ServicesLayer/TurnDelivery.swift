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
    package struct Instruction {
        package let text: String
        package let decision: HarnessDecision
        /// Блоки в порядке следования: имя, текст и размер.
        package let blocks: [HarnessPromptQuality.NamedBlock]

        package init(text: String, decision: HarnessDecision, blocks: [HarnessPromptQuality.NamedBlock]) {
            self.text = text
            self.decision = decision
            self.blocks = blocks
        }

    }

    /// Как поступить с архивом фрагментов для этого хода (для тестов).
    package enum ArchiveInjection {
        /// Боевой путь: `PromptArchiveService.shared` (nil, если импорт не удался).
        case automatic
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
    ///   инструментов; `homeDirectory` — откуда читать скиллы и MCP;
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
                      homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                      message: String = "",
                      localPlan: LocalQueryPlanResult? = nil,
                      harness: HarnessDecision? = nil,
                      previousRequest: String? = nil,
                      isMyCoderProject: Bool? = nil,
                      isGoalTurn: Bool = false,
                      archive: ArchiveInjection = .automatic,
                      mcpTools: [MCPToolDescriptor] = [],
                      mcpUnavailable: [String] = []) -> Instruction {
        let inMyCoder = isMyCoderProject
            ?? TaskInstructionCatalog.isMyCoderRepository(projectRoot: projectRoot)
        let decision = harness ?? TaskInstructionCatalog.harness(
            message: message, localPlan: localPlan,
            previousRequest: previousRequest, isMyCoderProject: inMyCoder)
        var tools = decision.tools
        // Goal-ход — автономное исполнение плана: шаг может классифицироваться
        // как «исследование», но план целиком включает правки. Без записи
        // модель физически не учили писать код (owner 2026-12-08).
        // Профильная верхняя граница применяется ПОСЛЕ апгрейда и не нарушается.
        if isGoalTurn, !tools.contains(.writeFile) {
            tools = HarnessDecisionLogic.codeTools(
                modules: decision.modules,
                allowGitMutation: false,
                allowSubagents: false
            )
        }
        if let profile {
            let bound = Set(profile.tools)
            tools = tools.filter { bound.contains($0) }
        }
        let advertised = tools.filter {
            PlanModeToolPolicy.decision(
                for: WebToolCall(name: $0.rawValue, arguments: [:]), mode: agentMode
            ) == .execute
        }
        let rules = [
            userRules,
            isProject && (decision.changesCode || tools.contains(.writeFile)) ? projectWorkflow : ""
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let skillIDs = AgentResourcesLoader.loadSkills(homeDirectory: homeDirectory).map(\.id)
        let mcpServerIDs = AgentResourcesLoader.loadMCPServers(homeDirectory: homeDirectory)
            .filter(\.isEnabled).map(\.id)

        var parts: [NamedBlock]
        switch route {
        case .openAICompatible, .web:
            // Fable-style conduct on one line: the full block would push
            // emulated web pastes over vendor budgets (Kimi ~4000B). The 0.1
            // uncertainty contract and the safety guardrail must reach web
            // routes too — compact form.
            parts = [NamedBlock(title: "Tool preamble", text: WebToolProtocolEmulator.systemPreamble(
                tools: advertised, userSystemPrompt: rules, projectRoot: projectRoot,
                isGitRepo: (try? GitRepository.repositoryRoot(for: projectRoot)) != nil))]
            parts.append(NamedBlock(title: "Tool guide", text: ToolInstructionGuide.build(
                tools: tools, agentMode: agentMode,
                skillIDs: skillIDs, mcpServerIDs: mcpServerIDs,
                mcpTools: mcpTools, mcpUnavailable: mcpUnavailable)))
            parts.append(NamedBlock(title: "Response conduct", text: HarnessPromptQuality.compactConductLine))
            parts.append(NamedBlock(title: "Uncertainty contract", text: HarnessPromptQuality.compactUncertaintyLine))
            parts.append(NamedBlock(title: "Safety", text: HarnessPromptQuality.compactSafetyGuardrail))
            parts.append(NamedBlock(title: "Git policy", text: HarnessPromptQuality.compactGitGuardrail))
            parts.append(NamedBlock(title: "Interactive questions & planning",
                                    text: HarnessPromptQuality.compactInteractiveQuestionsGuardrail))
            parts.append(HarnessPromptQuality.activeHarnessBlock(
                decision, tools: advertised, native: false))
            parts.append(contentsOf: HarnessPromptQuality.webBlocks(for: decision))
        default:
            // Blended: OpenCode-style collaboration core + Claude Code evidence
            // discipline, on top of the native tool contract.
            parts = [
                NamedBlock(title: "Collaboration core", text: HarnessPromptQuality.collaborationCore),
                NamedBlock(title: "Problem solving", text: HarnessPromptQuality.humanProblemSolvingGuidance),
                NamedBlock(title: "Interactive questions & planning",
                           text: HarnessPromptQuality.interactiveQuestionsGuardrail),
                HarnessPromptQuality.activeHarnessBlock(decision, tools: advertised, native: true)
            ]
            parts.append(contentsOf: HarnessPromptQuality.nativeBlocks(
                for: decision, agentMode: agentMode))
            parts.append(NamedBlock(title: "Native tool contract", text: """
            The runtime provides native tools and their argument schemas. Use the native tool interface; textual tool fences are not executed by this transport.
            Never claim a tool ran or a file changed before you see its result.
            Only claim actions after their tool results. Respect tool permissions and report evidence and remaining gaps.
            cwd: \(projectRoot)
            """))
            parts.append(NamedBlock(title: "Catalog", text: ToolCatalogSnapshot(
                tools: [], agentMode: agentMode,
                skillIDs: skillIDs, mcpServerIDs: mcpServerIDs
            ).text))
            if !rules.isEmpty {
                parts.append(NamedBlock(title: "Rules", text: rules))
            }
        }
        // Архив: только релевантные ходу фрагменты из белого списка,
        // с бюджетом; ход без подходящих ничего не получает.
        let trimmedPrevious = previousRequest?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isContinuation = TaskHarnessCues.isContinuation(message) && !trimmedPrevious.isEmpty
        let selection: PromptArchiveSelector.Selection?
        switch archive {
        case .automatic:
            selection = PromptArchiveService.shared.selection(
                decision: decision, message: message,
                isContinuation: isContinuation, isGoalTurn: isGoalTurn,
                plannerPicks: localPlan?.plan?.fragments ?? [])
        case .disabled:
            selection = nil
        case .selection(let fixed):
            selection = fixed
        }
        if let selection, !selection.fragments.isEmpty {
            parts.append(NamedBlock(title: "Reference guidance",
                                     text: PromptArchiveSelector.render(selection)))
        }
        let base = parts.map(\.text).joined(separator: "\n\n")
        let text = PlanModePromptBuilder.resolve(agentMode: agentMode, baseSystemPrompt: base)
        return Instruction(text: text, decision: decision, blocks: parts)
    }

    /// Текст системной инструкции хода — тот же результат, что `build`.
    ///
    /// - Input: параметры сборки, идентичные `build`.
    /// - Output: полный текст инструкции с напоминанием режима.
    /// - Dependencies: `build`.
    package static func systemInstruction(route: SendRoute, userRules: String, projectRoot: String,
                                  isProject: Bool, agentMode: AgentMode,
                                  profile: HarnessProfile? = nil,
                                  homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
                                  message: String = "",
                                  localPlan: LocalQueryPlanResult? = nil,
                                  harness: HarnessDecision? = nil,
                                  previousRequest: String? = nil,
                                  isMyCoderProject: Bool? = nil,
                                  isGoalTurn: Bool = false,
                                  archive: ArchiveInjection = .automatic,
                                  mcpTools: [MCPToolDescriptor] = [],
                                  mcpUnavailable: [String] = []) -> String {
        build(route: route, userRules: userRules, projectRoot: projectRoot,
              isProject: isProject, agentMode: agentMode, profile: profile,
              homeDirectory: homeDirectory, message: message, localPlan: localPlan,
              harness: harness, previousRequest: previousRequest,
              isMyCoderProject: isMyCoderProject, isGoalTurn: isGoalTurn,
              archive: archive, mcpTools: mcpTools,
              mcpUnavailable: mcpUnavailable).text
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
        var lines = ["Инструкция: \(instruction.text.utf8.count) Б · \(instruction.decision.summary)"]
        for block in instruction.blocks {
            lines.append("· \(block.title): \(block.bytes) Б")
        }
        return lines.joined(separator: "\n")
    }

    package static func embedded(system: String, context: String, request: String) -> String {
        TurnPresentation.payload(system: system, context: context, request: request)
    }

    package static func withSystem(_ system: String, modelText: String) -> String {
        guard !system.isEmpty else { return modelText }
        return "## Системная инструкция\n\(system)\n\n\(modelText)"
    }

    private typealias NamedBlock = HarnessPromptQuality.NamedBlock
}
