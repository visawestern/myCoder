import Foundation

import MyCoderCore
/// Нативные вызовы инструментов в цикле хода (книга, п. 2.1): какие схемы
/// отправлять провайдеру и как вернуть результаты в историю сообщений.
extension ChatPanelView {

    /// - Input: owning session captured when sending, before any chat switch.
    /// - Output: browser key for this turn, including the selected sibling if owned.
    /// - What: never borrow another chat's visible tab for background work.
    /// - Dependencies: WebBrowserCastLogic.
    package func browserToolTabKey(sessionID: String?) -> String {
        WebBrowserCastLogic.toolKey(current: appState.webBrowserCast.config,
            projectID: appState.selectedWorkspace?.id ?? "global",
            chatID: sessionID ?? appState.selectedSession?.id ?? "provider-default")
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
