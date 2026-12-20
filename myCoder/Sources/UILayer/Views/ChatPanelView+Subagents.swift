import Foundation

/// Launcher субагентов (вынесено из ChatPanelView+ToolLoop.swift, чтобы файл
/// не превышал лимит строк): разрешения наследуются от родителя, а карточка
/// одобрения приходит в родительский чат с пометкой субагента.
extension ChatPanelView {

    /// Строит launcher субагентов для текущей сессии/проекта.
    ///
    /// Вход: корень проекта, транспорт субагента, id чата, id сообщения
    /// и набор разрешённых инструментов.
    /// Выход: closure `(description, prompt) async -> String`.
    /// What: собирает Context с наследованием прав и каналом одобрения,
    /// который показывает карточку в родительском чате.
    /// Зависимости: `SubagentRunner`, `appState`, `messageStore`.
    package func subagentLauncher(
        projectRoot: String,
        transport: SubagentRunner.Transport,
        sessionID: String?,
        workingRoot: String? = nil,
        assistantID: String? = nil,
        allowedTools: Set<String> = SubagentRunner.readOnlyTools
    ) -> (String, String) async -> String {
        let parentSessionID = sessionID
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
            ?? ""
        let projectKey = appState.selectedWorkspace?.id ?? ChatSession.standaloneProjectKey
        let directory = appState.selectedWorkspace?.path ?? ChatSession.standaloneProjectKey
        // Разрешения наследуются от родителя (владелец 17.12): субагент видит
        // тот же набор инструментов, а нежёсткие вызовы спрашивают пользователя
        // карточкой в РОДИТЕЛЬСКОМ чате с пометкой субагента.
        let approvalRequest: ((WebToolCall) async -> Bool)? = assistantID.map { parentID in
            { call in
                let details = WebToolApprovalDetails(call: call, projectRoot: projectRoot)
                let approval = PendingToolApproval(
                    callID: UUID().uuidString,
                    tool: "subagent · " + call.name,
                    message: details.formattedMessage,
                    isDestructive: details.isDestructive
                )
                await MainActor.run {
                    self.enqueueLocalToolApprovals([approval], assistantID: parentID)
                }
                return await self.awaitLocalToolApproval(approval, assistantID: parentID)
            }
        }
        let context = SubagentRunner.Context(
            parentSessionID: parentSessionID,
            projectKey: projectKey,
            directory: directory,
            projectRoot: projectRoot,
            transport: transport,
            allowedTools: allowedTools,
            workingRoot: workingRoot,
            approvalRequest: approvalRequest,
            quotaGate: appState.environment.quotaGate,
            console: appState.environment.console,
            toolServices: appState.environment.toolServices
        )
        return { description, prompt in
            await SubagentRunner.launch(description: description, prompt: prompt, context: context)
        }
    }

}
