import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Единый набор инструментов промпта, провайдера и консоли")
struct TurnToolContractTests {
    private let route = SendRoute.openAICompatible(baseURL: "http://localhost/v1", apiKey: nil, model: "m")

    @Test("Проверяем каждую схему в сериализованном теле запроса", arguments: [
        "reviewer", "plan", "small", "ordinary", "compose", "all", "fallback"
    ])
    func wireAgreement(_ scenario: String) throws {
        let mode: AgentMode = scenario == "plan" ? .plan : (scenario == "compose" ? .compose : .build)
        let compact = scenario == "small" || scenario == "all"
        let text = scenario == "ordinary" ? "Объясни текущую структуру проекта"
            : "Исправь код, используй браузер и делегируй проверку независимому ревьюеру, закоммить"
        let fallback = LocalQueryPlanResult(status: .fallback(reason: "timeout"), dropped: [])
        let instruction = TurnDelivery.build(
            route: route, userRules: "", projectRoot: ".", isProject: false, agentMode: mode,
            profile: compact ? .minimal : nil, contextLimitTokens: compact ? 8_000 : 128_000,
            forceAllTools: scenario == "all", message: text,
            localPlan: scenario == "fallback" ? fallback : nil, archive: .disabled)
        let contract = instruction.contract
        let messages = [DirectChatMessage(role: "system", content: instruction.text)]
        let body = DirectChatClient.requestBody(
            model: "m", messages: messages, tools: contract.nativeTools(supported: true))
        let bytes = try body.encoded()
        let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let tools = try #require(json["tools"] as? [[String: Any]])
        let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(names == contract.names)
        #expect(names == instruction.decision.tools.map(\.rawValue))
        #expect(instruction.contractLine.hasPrefix("контракт: \(names.count) инструментов"))
        #expect(contract.consoleLines.allSatisfy { $0.count <= 400 })
        #expect(contract.nativeTools(supported: false) == nil)
        let prompt = try #require((json["messages"] as? [[String: Any]])?.first?["content"] as? String)
        let invalid = prompt.components(separatedBy: "\n").filter {
            !HarnessDecisionLogic.missingTools(requiredBy: [$0], tools: contract.tools).isEmpty
        }
        #expect(invalid.isEmpty)
        for tool in WebEmulatedTool.allCases {
            let included = names.contains(tool.rawValue)
            #expect(prompt.contains("- \(tool.rawValue) args:") == included)
            #expect(contract.exclusions[tool] == nil ? included : !included)
        }
        let restricted = mode == .plan || mode == .compose
        #expect(contract.delegationUnavailable == restricted)
        #expect(contract.delegationBlockedByMode == (restricted ? mode : nil))
        switch scenario {
        case "small", "reviewer":
            #expect(names.contains("task"))
            #expect(names.contains("git_commit"))
            #expect(names.contains("browser_fetch"))
        case "plan":
            #expect(names.contains("task_create"))
            #expect(prompt.contains("- task_create args: \(WebEmulatedTool.taskCreate.argumentSchema)"))
            #expect(!names.contains("task"))
            #expect(!names.contains("git_commit"))
            #expect(names.contains("write_file"))
            #expect(!prompt.contains("OWN dedicated subagent"))
        case "compose":
            #expect(!names.contains("task"))
            #expect(!names.contains("write_file"))
        case "all", "fallback":
            #expect(names == WebEmulatedTool.allCases.map(\.rawValue))
        default:
            #expect(!names.contains("task"))
            #expect(!names.contains("git_push"))
        }
    }

    @Test("Внешний транспорт без делегирования предупреждает даже с полным профилем")
    func unsupportedDelegation() {
        let text = "Делегируй ревью субагенту"
        let result = TurnDelivery.build(
            route: .acp, userRules: "", projectRoot: ".", isProject: false,
            agentMode: .build, forceAllTools: true, message: text, archive: .disabled)
        #expect(result.contract.delegationUnavailable)
        #expect(!result.decision.tools.contains(.task))
        #expect(!result.text.contains("OWN dedicated subagent"))
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [result.text], tools: result.contract.tools).isEmpty)
    }

    @Test("Косвенные падежи в запросе и правилах требуют один и тот же task", arguments: [
        "Поручи проверку независимому агенту.", "Привлеки отдельного агента.",
        "Проверь независимыми агентами."
    ])
    func inflectedAgent(_ text: String) throws {
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [text], tools: []) == [.task])
        for transport in [route, .acp] {
            let result = TurnDelivery.build(
                route: transport, userRules: "", projectRoot: ".", isProject: false, agentMode: .build,
                profile: .minimal, contextLimitTokens: 8_000, message: text, archive: .disabled)
            if case .acp = transport {
                #expect(result.contract.delegationUnavailable)
                #expect(!result.contract.names.contains("task"))
            } else {
                #expect(!result.contract.delegationUnavailable)
                let tools = try #require(result.contract.nativeTools(supported: true))
                #expect(tools.map(\.name).contains("task"))
                #expect(result.text.contains("- task args:"))
            }
        }
    }

    @Test("Общие слова о задании и агентстве не запрашивают субагента")
    func unrelatedAgent() {
        let text = "Посмотри отчёт независимого агентства. Use the task description."
        #expect(!TaskHarnessCues(message: text).delegation)
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [text], tools: []).isEmpty)
    }

    @Test("Детектор знает все имена, не принимает task_create за task", arguments: WebEmulatedTool.allCases)
    func references(_ tool: WebEmulatedTool) {
        for instruction in ["tool: \(tool.rawValue)", "\(tool.rawValue)(input)",
                            "Инструмент «\(tool.rawValue)»", "Invoke '\(tool.rawValue)'",
                            "Call `\(tool.rawValue)` now.", "Вызови инструмент \(tool.rawValue).",
                            "You must use the \(tool.rawValue) tool."] {
            #expect(HarnessDecisionLogic.missingTools(requiredBy: [instruction], tools: []) == [tool])
            #expect(HarnessDecisionLogic.missingTools(requiredBy: [instruction], tools: [tool]).isEmpty)
        }
    }

    @Test("Описание аргумента не требует делегирования, но настоящая ссылка остаётся видна")
    func argumentDescriptionIsNotAToolReference() {
        let doc = #"- task_create args: {"content":"<task text>","status":"<optional>"}"#
        let allowed: [WebEmulatedTool] = [.taskCreate]
        let localized = "Пример аргумента: <task описание>. Строка не просит ничего выполнить."
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [localized], tools: allowed).isEmpty)
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [doc], tools: allowed).isEmpty)
        for reference in ["Call task", "Вызови task", "`task`", "<task>", "<task/>",
                          #"<task mode="review">"#, #"<task id='x' />"#] {
            let mixed = "Документация: " + doc + ". " + reference
            #expect(HarnessDecisionLogic.missingTools(requiredBy: [mixed], tools: allowed) == [.task])
        }
        #expect(HarnessDecisionLogic.missingTools(requiredBy: ["Call task_create"], tools: []) == [.taskCreate])
    }

    @Test("Установленный навык упоминается только при доступном инструменте")
    func skillAvailability() {
        for tools in [[WebEmulatedTool.readFile], [.readFile, .skill]] {
            let text = ToolInstructionGuide.build(tools: tools, skillIDs: ["example"], size: .small)
            #expect(text.contains("Use the skill tool") == tools.contains(.skill))
        }
        let note = "Wait for a background task (started earlier)."
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [note], tools: []).isEmpty)
    }

    @Test("В планировании просьба о ревьюере не открывает task даже при полном каталоге")
    func restrictedReview() {
        for mode in [AgentMode.plan, .compose] {
            let instruction = TurnDelivery.build(
                route: route, userRules: "", projectRoot: ".", isProject: false, agentMode: mode,
                forceAllTools: true, message: "Поручи проверку независимому ревьюеру", archive: .disabled)
            let contract = instruction.contract
            #expect(contract.delegationBlockedByMode == mode)
            #expect(!contract.tools.contains(.task))
            let blocks = contract.consistentBlocks([
                .init(title: "Workflow", text: "Keep the evidence.\ntask(input)\nИнструмент «task»")
            ])
            #expect(blocks.map(\.text) == ["Keep the evidence."])
            #expect(HarnessDecisionLogic.missingTools(requiredBy: [instruction.text], tools: contract.tools).isEmpty)
        }
    }

    @Test("Имена MCP совпадают с нативными схемами, а режим plan запрещает неизвестные инструменты")
    func mcpTools() throws {
        let item = MCPToolDescriptor(serverID: "docs", name: "lookup", description: "Read docs",
                                     inputSchemaJSON: #"{"type":"object","properties":{}}"#)
        for mode in [AgentMode.build, .plan] {
            let result = TurnDelivery.build(route: route, userRules: "", projectRoot: ".",
                                            isProject: false, agentMode: mode,
                                            message: "Объясни код", archive: .disabled, mcpTools: [item])
            let entries = try #require(result.contract.nativeTools(supported: true))
            let names = try entries.map { schema in
                let wireName = try #require(schema.json["function"]?["name"]?.stringValue)
                #expect(wireName == schema.name)
                return wireName
            }
            #expect(names == result.contract.names)
            #expect(names.contains(item.qualifiedName) == (mode == .build))
            #expect(result.text.contains("### " + item.qualifiedName) == (mode == .build))
        }
    }
}
