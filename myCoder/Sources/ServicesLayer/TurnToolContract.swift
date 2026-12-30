import Foundation
import MyCoderCore

/// Один снимок возможностей на весь ход, включая повторные запросы и роль исполнителя.
package struct TurnToolContract: Sendable {
    package let tools: [WebEmulatedTool]
    package let mcp: [MCPToolDescriptor]
    package let exclusions: [WebEmulatedTool: String]
    package let delegationUnavailable: Bool
    package let delegationBlockedByMode: AgentMode?
    // nil distinguishes legacy/preview construction from explicit execution capture.
    private let capturedMCPBindings: [CapturedTurnToolAdmission.MCPBinding]?

    /// - Input: this immutable contract's same-discovery witnesses, if capture was requested.
    /// - Output: matching execution boundary or nil for the unchanged legacy/preview path.
    /// - What: derive only from what was actually advertised; no later registry lookup here.
    /// - Dependencies: CapturedTurnToolAdmission.
    package var capturedAdmission: CapturedTurnToolAdmission? {
        capturedMCPBindings.map { .init(contract: self, capturedMCPBindings: $0) }
    }

    package var names: [String] { tools.map(\.rawValue) + mcp.map(\.qualifiedName) }

    /// - Input: retained and newly supplied exact execution snapshots.
    /// - Output: true only for unchanged built-ins, advertised descriptors and captured MCP witnesses.
    /// - What: same tool names or wire schemas alone cannot prove the original connection incarnation.
    /// - Dependencies: byte-exact descriptor fields and MCPBinding equality.
    package func matchesCapturedExecutionSnapshot(_ other: Self) -> Bool {
        guard tools == other.tools, mcp.count == other.mcp.count,
              capturedMCPBindings == other.capturedMCPBindings,
              delegationUnavailable == other.delegationUnavailable,
              delegationBlockedByMode == other.delegationBlockedByMode
        else { return false }
        return zip(mcp, other.mcp).allSatisfy { pair in
            let (left, right) = pair
            return left.serverID.utf8.elementsEqual(right.serverID.utf8)
                && left.name.utf8.elementsEqual(right.name.utf8)
                && left.qualifiedName.utf8.elementsEqual(right.qualifiedName.utf8)
                && left.description.utf8.elementsEqual(right.description.utf8)
                && left.inputSchemaJSON.utf8.elementsEqual(right.inputSchemaJSON.utf8)
        }
    }

    /// - Input: решение классификатора, запрос, профиль, бюджет, режим и доступные MCP.
    /// - Output: упорядоченные инструменты и причины каждого исключения.
    /// - What: явный запрос сильнее автоматического сужения. Запрет режима или
    ///   отсутствие моста делегирования не снимаются даже кнопкой всех инструментов.
    /// - Dependencies: HarnessDecisionLogic, PlanModeToolPolicy, TaskHarnessCues.
    package init(decision: HarnessDecision, message: String, route: SendRoute, agentMode: AgentMode,
                 profile: HarnessProfile?, size: PromptSizeClass, goal: Bool, all: Bool,
                 plannerUnavailable: Bool, mcpTools: [MCPToolDescriptor],
                 capturedMCPBindings: [CapturedTurnToolAdmission.MCPBinding]? = nil) {
        let cues = TaskHarnessCues(message: message)
        var selected = Set(decision.tools)
        if goal {
            selected.formUnion(HarnessDecisionLogic.codeTools(
                modules: decision.modules, allowGitMutation: false, allowSubagents: false))
        }
        // При полном кодовом workflow есть обязательное правило про отдельного исполнителя.
        if decision.changesCode && size != .small { selected.insert(.task) }
        var reasons: [WebEmulatedTool: String] = [:]
        if all || plannerUnavailable {
            selected = Set(WebEmulatedTool.allCases)
        } else {
            if let profile {
                let bound = Set(profile.tools)
                for tool in selected.subtracting(bound) {
                    reasons[tool] = "вне профиля \(profile.rawValue)"
                }
                selected.formIntersection(bound)
            }
            if size == .small {
                var budget = Set(HarnessProfile.minimal.tools + [.askUser, .task])
                if !decision.modules.isDisjoint(with: [.research, .web, .media]) {
                    budget.formUnion([.webSearch, .webFetch, .browserFetch])
                }
                for tool in selected.subtracting(budget) { reasons[tool] = "бюджет модели" }
                selected.formIntersection(budget)
            }
            selected = Set(HarnessDecisionLogic.forcedTools(cues: cues, current: Array(selected)))
            if cues.delegation { selected.insert(.task) }
        }
        switch route {
        case .acp, .none:
            selected.remove(.task)
            reasons[.task] = "нет моста делегирования"
        case .mimoServe, .openAICompatible:
            break
        }
        for tool in WebEmulatedTool.allCases {
            if !PlanModeToolPolicy.advertises(tool, mode: agentMode) {
                selected.remove(tool)
                reasons[tool] = "режим \(agentMode.rawValue)"
            } else if selected.contains(tool) {
                reasons.removeValue(forKey: tool)
            } else if reasons[tool] == nil {
                reasons[tool] = "классификатор"
            }
        }
        tools = WebEmulatedTool.allCases.filter(selected.contains)
        exclusions = reasons
        delegationUnavailable = cues.delegation && !selected.contains(.task)
        delegationBlockedByMode = delegationUnavailable && !PlanModeToolPolicy.advertises(.task, mode: agentMode)
            ? agentMode : nil
        self.capturedMCPBindings = capturedMCPBindings
        mcp = Self.advertisedMCP(mcpTools, bindings: capturedMCPBindings, mode: agentMode, size: size)
    }

    /// - Input: one discovery and optional actual connection witnesses, captured mode and prompt size.
    /// - Output: the sole ordered MCP catalog used by both text and native schemas.
    /// - What: opt-in execution uses only verified descriptors; legacy/preview retains its existing catalog.
    /// - Dependencies: CapturedTurnToolAdmission, PlanModeToolPolicy.
    private static func advertisedMCP(_ tools: [MCPToolDescriptor],
                                      bindings: [CapturedTurnToolAdmission.MCPBinding]?,
                                      mode: AgentMode, size: PromptSizeClass) -> [MCPToolDescriptor] {
        guard !PlanModeToolPolicy.isReadOnlyMode(mode), size != .small else { return [] }
        let candidates = bindings.map {
            CapturedTurnToolAdmission.verifiedMCPDescriptors(tools, bindings: $0)
        } ?? tools
        var seen = Set<String>()
        return candidates.sorted { $0.qualifiedName < $1.qualifiedName }.filter {
            Self.parameters(for: $0) != nil && seen.insert($0.qualifiedName).inserted
        }
    }

    /// - Input: дескриптор подключённого MCP-сервера.
    /// - Output: схема объекта параметров либо nil для непригодного JSON.
    /// - What: проверяет целостность схемы до публикации имени в любом из каналов.
    /// - Dependencies: `JSONValue.decode`.
    private static func parameters(for descriptor: MCPToolDescriptor) -> JSONValue? {
        do {
            let schema = try JSONValue.decode(Data(descriptor.inputSchemaJSON.utf8))
            return schema.objectValue == nil ? nil : schema
        } catch {
            return nil
        }
    }

    /// - Input: поддерживает ли выбранный транспорт function calling.
    /// - Output: JSON-схемы ровно тех имён, что видит модель в инструкции.
    /// - What: не пересчитывает разрешения по текущему состоянию экрана.
    /// - Dependencies: WebToolNativeSchema, MCPToolDescriptor.
    package func nativeTools(supported: Bool) -> [ToolSchema]? {
        guard supported, !names.isEmpty else { return nil }
        let extra: [ToolSchema] = mcp.compactMap { item in
            Self.parameters(for: item).map {
                ToolSchema(name: item.qualifiedName, description: item.description, parameters: $0)
            }
        }
        return WebToolNativeSchema.tools(for: tools) + extra
    }

    /// - Input: нет.
    /// - Output: заголовок, включённые имена и исключения, сгруппированные по причине.
    /// - What: дробит длинные перечни до попадания в ограничитель консоли (400 знаков).
    /// - Dependencies: WebEmulatedTool.allCases.
    package var consoleLines: [String] {
        var lines = ["контракт: \(names.count) инструментов, исключены: \(exclusions.count)"]
        /// - Input: префикс группы и её упорядоченные имена инструментов.
        /// - Output: дописывает непустые строки группы в lines.
        /// - What: переносит очередное имя на новую строку перед лимитом 400 знаков.
        /// - Dependencies: буфер lines из consoleLines.
        func append(_ label: String, _ names: [String]) {
            var line = label
            for name in names {
                if line.count + name.count + 2 > 400 {
                    lines.append(line)
                    line = label
                }
                line += (line == label ? " " : ", ") + name
            }
            if line != label { lines.append(line) }
        }
        append("включены:", tools.map(\.rawValue))
        if !mcp.isEmpty {
            let counts = Dictionary(grouping: mcp, by: \.serverID).mapValues(\.count)
            let summary = counts.keys.sorted().map { "\($0) × \(counts[$0] ?? 0)" }.joined(separator: ", ")
            let label = "каталог MCP · инструментов \(mcp.count) · серверов \(counts.count)"
            let detail = label + " · " + summary
            lines.append(detail.count <= 400 ? detail : label)
        }
        for reason in Set(exclusions.values).sorted() {
            append("исключены (\(reason)):", WebEmulatedTool.allCases.filter { exclusions[$0] == reason }.map(\.rawValue))
        }
        return lines
    }
}

extension TurnToolContract {
    /// - Input: блоки после применения бюджета, режима взаимодействия и архива.
    /// - Output: рабочие правила для возможностей этого хода.
    /// - What: не добавляет новую возможность по упоминанию в подсказке.
    ///   Ограничения владельца и правила безопасности сохраняются отдельно.
    /// - Dependencies: HarnessDecisionLogic.missingTools, HarnessPromptQuality.NamedBlock, TurnRulePrompt.
    package func consistentBlocks(_ blocks: [HarnessPromptQuality.NamedBlock]) -> [HarnessPromptQuality.NamedBlock] {
        blocks.compactMap { block in
            switch block.title {
            case "Rules", "Safety", "Tool preamble", "Tool guide", "Native tool contract", "Catalog":
                return block
            case "Reference guidance":
                return .init(title: block.title, text: TurnRulePrompt.scoped(block.text, allowed: names, archiveTools: tools))
            default: break
            }
            let lines = block.text.components(separatedBy: "\n").compactMap { line -> String? in
                guard !HarnessDecisionLogic.missingTools(requiredBy: [line], tools: tools).isEmpty else { return line }
                switch block.title {
                case "Git policy", "Collaboration core":
                    // Сохраняем запреты даже в ходе, где мутации git не рекламируются.
                    return "Git: never run git through the shell. Use only listed tools. Branch changes, checkout, pull, reset, restore, clean and rebase require the user's direct permission in this dialogue. Never restore a damaged file with checkout. Repair it manually."
                case "Engineering delivery gate":
                    return "Check each requirement against reproducible evidence. Report any independent validation still needed."
                default:
                    return nil
                }
            }
            let text = lines.joined(separator: "\n")
            return text.isEmpty ? nil : .init(title: block.title, text: text)
        }
    }
}
