import Foundation

/// The "Tool calls" role in the chat tool loop (owner 2026-12-13): turns an
/// announced action or a broken call block into one real call. Only in
/// router mode, only when the role is on and has an OpenAI-compatible model.
extension ChatPanelView {

    /// - Input: ответ рабочей модели, переписка хода, id чата.
    /// - Output: один вызов или nil (тогда ход идёт как раньше: подсказка
    ///   модели о битом блоке или о необъявленном действии).
    /// - What: вызов проходит те же проверки доступа и подтверждения, что и любой.
    /// - Dependencies: `ToolCallRoleClient`, `RoleTransportResolver`,
    ///   `AppState.recordRouteJournalEntry`.
    package func toolCallRoleRepair(response: String,
                            conversation: [DirectChatMessage],
                            sessionID: String?) async -> WebToolCall? {
        guard ToolCallRoleClient.shouldAsk(response: response) else { return nil }
        let resolved = await MainActor.run { () -> (ModelAssignment, RoleTransportKind)? in
            let config = appState.modelRoutingConfiguration
            guard config.mode == .perRole, config.isRoleEnabled(.toolCall),
                  let assignment = config.assignments[.toolCall], assignment.isComplete else { return nil }
            return (assignment, RoleTransportResolver.kind(for: assignment, context: appState.roleTransportContext()))
        }
        guard let resolved,
              case .openAICompatible(let baseURL, let apiKey, let model) = resolved.1 else { return nil }
        let assignment = resolved.0
        let request = conversation.last(where: { $0.role == "user" })?.content ?? ""
        let startedAt = Date()
        let call = await ToolCallRoleClient.send(
            baseURL: baseURL, apiKey: apiKey, model: model,
            prompt: ToolCallRoleClient.prompt(userRequest: request, modelResponse: response)
        )
        await MainActor.run {
            appState.recordRouteJournalEntry(TurnRouteJournalEntry(
                id: UUID().uuidString, sessionID: sessionID, role: .toolCall, assignment: assignment,
                startedAt: startedAt, finishedAt: Date(), inputArtifacts: ["execution"],
                result: call.map { "\($0.name) \($0.arguments)" }, usage: nil, rawResponses: nil,
                error: call == nil ? "no tool call returned" : nil
            ))
        }
        return call
    }
}
