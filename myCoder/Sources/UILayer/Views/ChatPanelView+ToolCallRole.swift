import Foundation

/// The "Tool calls" role in the chat tool loop (owner 2026-12-13): turns an
/// announced action or a broken call block into one real call. Only in
/// router mode, only when the role is on and has an OpenAI-compatible model.
extension ChatPanelView {

    /// Оба шага ремонта вызова со строками консоли (книга, п. 2.4).
    ///
    /// - Input: ответ рабочей модели, его `finish_reason`, переписка хода и
    ///   окружение ремонта (чат, модель, ход).
    /// - Output: вызовы, которые дал ремонт (пусто — не дал), и был ли
    ///   таймаут ремонта (тогда ход продолжается с подсказкой модели).
    /// - What: сначала внутренняя модель, затем роль «Tool calls»; ответ,
    ///   оборванный лимитом вывода, не ремонтируется.
    /// - Dependencies: `WebToolCallRepairLogic.tracedRepair`, `toolCallRoleRepair`.
    package func repairToolCalls(response: String,
                                 finishReason: String?,
                                 conversation: [DirectChatMessage],
                                 context: ToolCallRepairContext) async -> (calls: [WebToolCall], timedOut: Bool) {
        let internalOutcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: response, finishReason: finishReason, context: context)
        if !internalOutcome.calls.isEmpty { return (internalOutcome.calls, false) }
        let roleOutcome = await toolCallRoleRepair(
            response: response, finishReason: finishReason,
            conversation: conversation, context: context)
        return (roleOutcome.calls, [internalOutcome, roleOutcome].contains(.timedOut))
    }

    /// - Input: ответ рабочей модели, его `finish_reason`, переписка хода,
    ///   окружение ремонта.
    /// - Output: итог ремонта ролью (`.repaired` с одним вызовом; иначе ход
    ///   идёт как раньше: подсказка модели о битом блоке или о необъявленном
    ///   действии).
    /// - What: вызов проходит те же проверки доступа и подтверждения, что и
    ///   любой; старт, итог и длительность — строками консоли.
    /// - Dependencies: `ToolCallRoleClient`, `RoleTransportResolver`,
    ///   `ToolCallRepairTrace`, `AppState.recordRouteJournalEntry`.
    package func toolCallRoleRepair(response: String,
                                    finishReason: String?,
                                    conversation: [DirectChatMessage],
                                    context: ToolCallRepairContext) async -> ToolCallRepairOutcome {
        guard ToolCallRoleClient.shouldAsk(response: response) else { return .notNeeded }
        let resolved = await MainActor.run { () -> (ModelAssignment, RoleTransportKind)? in
            let config = appState.modelRoutingConfiguration
            guard config.mode == .perRole, config.isRoleEnabled(.toolCall),
                  let assignment = config.assignments[.toolCall], assignment.isComplete else { return nil }
            return (assignment, RoleTransportResolver.kind(for: assignment, context: appState.roleTransportContext()))
        }
        guard let resolved,
              case .openAICompatible(let baseURL, let apiKey, let model) = resolved.1 else { return .notNeeded }
        let assignment = resolved.0
        let request = conversation.last(where: { $0.role == "user" })?.content ?? ""
        let sessionID = context.sessionID
        return await ToolCallRepairTrace.run(
            stage: .toolCallRole, wantsRepair: true, finishReason: finishReason,
            timeout: ToolCallRoleClient.requestTimeout, context: context
        ) {
            let startedAt = Date()
            let outcome: ToolCallRepairOutcome
            do {
                let call = try await ToolCallRoleClient.send(
                    baseURL: baseURL, apiKey: apiKey, model: model,
                    prompt: ToolCallRoleClient.prompt(userRequest: request, modelResponse: response)
                )
                outcome = call.map { ToolCallRepairOutcome.repaired([$0]) } ?? .noCalls
            } catch {
                outcome = ToolCallRepairTrace.outcome(for: error)
            }
            await MainActor.run {
                appState.recordRouteJournalEntry(TurnRouteJournalEntry(
                    id: UUID().uuidString, sessionID: sessionID, role: .toolCall, assignment: assignment,
                    startedAt: startedAt, finishedAt: Date(), inputArtifacts: ["execution"],
                    result: outcome.calls.first.map { "\($0.name) \($0.arguments)" }, usage: nil, rawResponses: nil,
                    error: outcome.failureSummary
                ))
            }
            return outcome
        }
    }
}
