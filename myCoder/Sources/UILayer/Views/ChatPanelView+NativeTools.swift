import Foundation

import MyCoderCore
/// Нативные вызовы инструментов в цикле хода (книга, п. 2.1): какие схемы
/// отправлять провайдеру и как вернуть результаты в историю сообщений.
extension ChatPanelView {

    /// - Input: режим агента.
    /// - Output: JSON Schema инструментов для `tools` или nil, если провайдер
    ///   не поддерживает toolcall.
    /// - What: набор инструментов хода фильтруется политикой режима (в plan
    ///   write/edit пробуются плановым путём, как в каталоге контракта).
    /// - Dependencies: `ProviderCapabilityGates`, `WebToolNativeSchema`,
    ///   `PlanModeToolPolicy`.
    package func nativeTurnTools(agentMode: AgentMode) -> [[String: Any]]? {
        guard appState.supportsToolcallForSelection else { return nil }
        let tools = WebEmulatedTool.allCases.filter { tool in
            let probeArgs: [String: String] =
                ([.writeFile, .appendFile, .editFile].contains(tool) && agentMode == .plan)
                ? ["path": "plan.md"] : [:]
            return PlanModeToolPolicy.decision(
                for: WebToolCall(name: tool.rawValue, arguments: probeArgs),
                mode: agentMode
            ) == .execute
        }
        return WebToolNativeSchema.tools(for: tools)
    }

    /// Дописывает в историю реплику ассистента и результаты вызовов.
    ///
    /// - Input: текст ответа, результат стрима, число нативных вызовов,
    ///   тексты результатов по порядку prepared-вызовов, история.
    /// - Output: нет (история меняется на месте).
    /// - What: нативные вызовы получают `role: tool` с `tool_call_id`
    ///   (провайдер этого требует), остальные результаты уходят текстом; без
    ///   нативных вызовов всё как раньше — assistant + user.
    /// - Dependencies: `DirectChatMessage`, `NativeToolCall`.
    package func appendToolIterationToConversation(
        response: String,
        result: DirectChatResult,
        nativeCallCount: Int,
        resultsBlockParts: [String],
        conversation: inout [DirectChatMessage]
    ) {
        guard nativeCallCount > 0 else {
            conversation.append(DirectChatMessage(role: "assistant", content: response))
            conversation.append(DirectChatMessage(role: "user", content: resultsBlockParts.joined()))
            return
        }
        conversation.append(DirectChatMessage(
            role: "assistant", content: response,
            toolCalls: Array(result.toolCalls.prefix(nativeCallCount))))
        for (index, call) in result.toolCalls.prefix(nativeCallCount).enumerated()
        where index < resultsBlockParts.count {
            conversation.append(DirectChatMessage(
                role: "tool", content: resultsBlockParts[index],
                toolCallID: call.id))
        }
        let rest = resultsBlockParts.dropFirst(nativeCallCount).joined()
        if !rest.isEmpty {
            conversation.append(DirectChatMessage(role: "user", content: rest))
        }
    }
}
