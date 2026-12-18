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
        let bytes = try JSONSerialization.data(withJSONObject: body)
        let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let tools = try #require(json["tools"] as? [[String: Any]])
        let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        #expect(names == contract.names)
        #expect(names == instruction.decision.tools.map(\.rawValue))
        #expect(instruction.contractLine.hasPrefix("контракт: \(names.count) инструментов"))
        #expect(contract.consoleLines.allSatisfy { $0.count <= 400 })
        #expect(contract.nativeTools(supported: false) == nil)
        let prompt = try #require((json["messages"] as? [[String: Any]])?.first?["content"] as? String)
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [prompt], tools: contract.tools).isEmpty)
        for tool in WebEmulatedTool.allCases {
            let included = names.contains(tool.rawValue)
            #expect(prompt.contains("- \(tool.rawValue) args:") == included)
            #expect(contract.exclusions[tool] == nil ? included : !included)
        }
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

    @Test("Детектор знает все имена, не принимает task_create за task", arguments: WebEmulatedTool.allCases)
    func references(_ tool: WebEmulatedTool) {
        let instruction = "Call `\(tool.rawValue)` now."
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [instruction], tools: []) == [tool])
        #expect(HarnessDecisionLogic.missingTools(requiredBy: [instruction], tools: [tool]).isEmpty)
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

    @Test("Имена MCP совпадают с нативными схемами, а режим plan запрещает неизвестные инструменты")
    func mcpTools() throws {
        let item = MCPToolDescriptor(serverID: "docs", name: "lookup", description: "Read docs",
                                     inputSchemaJSON: #"{"type":"object","properties":{}}"#)
        for mode in [AgentMode.build, .plan] {
            let result = TurnDelivery.build(route: route, userRules: "", projectRoot: ".",
                                            isProject: false, agentMode: mode,
                                            message: "Объясни код", archive: .disabled, mcpTools: [item])
            let entries = try #require(result.contract.nativeTools(supported: true))
            let names = entries.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            #expect(names == result.contract.names)
            #expect(names.contains(item.qualifiedName) == (mode == .build))
            #expect(result.text.contains("### " + item.qualifiedName) == (mode == .build))
        }
    }
}
