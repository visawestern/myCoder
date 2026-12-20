import Foundation

import MyCoderCore

/// Модель роли «Tool calls» для ремонта вызова: OpenAI-совместимая точка.
package struct ToolCallRoleTarget: Sendable {
    package let assignment: ModelAssignment
    package let baseURL: String
    package let apiKey: String?
    package let model: String

    /// - Input: назначение роли и точка её модели.
    /// - Output: цель ремонта.
    /// - What: хранит, куда отправлять запрос ремонта.
    /// - Dependencies: нет.
    package init(assignment: ModelAssignment, baseURL: String, apiKey: String?, model: String) {
        self.assignment = assignment
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }
}

/// Ремонт текстового вызова инструмента для движка (книга, п. 2.4, 3.1):
/// сначала внутренняя модель, затем роль «Tool calls». Запросы к моделям
/// живут здесь, а не во вью; вью даёт только настройки роли и журнал.
package struct ToolCallRepairService {
    /// Цель роли читается в момент ремонта: настройки могут смениться.
    private let roleTarget: @MainActor @Sendable () -> ToolCallRoleTarget?
    /// Запись узла роли в журнал маршрута.
    private let journal: @MainActor @Sendable (TurnRouteJournalEntry) -> Void
    private let context: ToolCallRepairContext

    /// - Input: чтение цели роли, журнал маршрута и окружение ремонта.
    /// - Output: сервис ремонта хода.
    /// - What: связывает ремонт с настройками и журналом приложения.
    /// - Dependencies: нет.
    package init(roleTarget: @escaping @MainActor @Sendable () -> ToolCallRoleTarget?,
                 journal: @escaping @MainActor @Sendable (TurnRouteJournalEntry) -> Void,
                 context: ToolCallRepairContext) {
        self.roleTarget = roleTarget
        self.journal = journal
        self.context = context
    }

    /// - Input: нет.
    /// - Output: ремонт для `TurnEngine`.
    /// - What: передаёт исход ремонта со сведениями о таймауте в текстовый ход движка.
    /// - Dependencies: `ChatTurnToolCallRepairer`, `repair`.
    package func engineRepairer() -> ChatTurnToolCallRepairer {
        ChatTurnToolCallRepairer(onTurnStarted: {
            await context.stats.recordStartedTurn(model: context.model, turnID: context.turnID)
        }) { response, finishReason, conversation in
            await self.repair(response: response, finishReason: finishReason, conversation: conversation)
        }
    }

    /// Оба шага ремонта со строками консоли (книга, п. 2.4).
    ///
    /// - Input: ответ рабочей модели, его `finish_reason`, переписка и запрос внутренней модели.
    /// - Output: вызовы, которые дал ремонт (пусто — не дал), и был ли
    ///   таймаут ремонта (тогда ход продолжается с подсказкой модели).
    /// - What: сначала внутренняя модель, затем роль «Tool calls»; ответ,
    ///   оборванный лимитом вывода, не ремонтируется.
    /// - Dependencies: `WebToolCallRepairLogic.tracedRepair`, `roleRepair`.
    package func repair(
        response: String,
        finishReason: String?,
        conversation: [DirectChatMessage],
        completeInternal: ([DirectChatMessage]) async throws -> String = WebToolCallRepairLogic.internalModelCompletion
    ) async -> (calls: [WebToolCall], timedOut: Bool) {
        let internalOutcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: response, finishReason: finishReason, context: context, completion: completeInternal)
        // A stopped internal repair must not dispatch a second model.
        guard !Task.isCancelled else { return ([], false) }
        if !internalOutcome.calls.isEmpty { return (internalOutcome.calls, false) }
        let roleOutcome = await roleRepair(response: response, finishReason: finishReason,
                                           conversation: conversation)
        return (roleOutcome.calls, [internalOutcome, roleOutcome].contains(.timedOut))
    }

    /// - Input: ответ рабочей модели, его `finish_reason`, переписка хода.
    /// - Output: итог ремонта ролью (`.repaired` с одним вызовом; иначе ход
    ///   идёт как раньше: подсказка модели о битом блоке или о необъявленном
    ///   действии).
    /// - What: вызов проходит те же проверки доступа и подтверждения, что и
    ///   любой; старт, итог и длительность — строками консоли, узел роли —
    ///   в журнале маршрута.
    /// - Dependencies: `ToolCallRoleClient`, `ToolCallRepairTrace`.
    package func roleRepair(response: String, finishReason: String?,
                            conversation: [DirectChatMessage]) async -> ToolCallRepairOutcome {
        guard !Task.isCancelled, ToolCallRoleClient.shouldAsk(response: response),
              let target = await roleTarget(), !Task.isCancelled else { return .notNeeded }
        let request = conversation.last(where: { $0.role == "user" })?.content ?? ""
        let sessionID = context.sessionID
        let journal = journal
        return await ToolCallRepairTrace.run(
            stage: .toolCallRole, wantsRepair: true, finishReason: finishReason,
            timeout: ToolCallRoleClient.requestTimeout, context: context
        ) {
            // The trace can suspend before dispatch. Do not journal a request that never started.
            guard !Task.isCancelled else { return ToolCallRepairTrace.outcome(for: CancellationError()) }
            let startedAt = Date()
            let outcome: ToolCallRepairOutcome
            do {
                let call = try await ToolCallRoleClient.send(
                    baseURL: target.baseURL, apiKey: target.apiKey, model: target.model,
                    prompt: ToolCallRoleClient.prompt(userRequest: request, modelResponse: response))
                outcome = call.map { ToolCallRepairOutcome.repaired([$0]) } ?? .noCalls
            } catch {
                outcome = ToolCallRepairTrace.outcome(for: error)
            }
            let entry = TurnRouteJournalEntry(
                id: UUID().uuidString, sessionID: sessionID, role: .toolCall, assignment: target.assignment,
                startedAt: startedAt, finishedAt: Date(), inputArtifacts: ["execution"],
                result: outcome.calls.first.map { "\($0.name) \($0.arguments)" }, usage: nil, rawResponses: nil,
                error: outcome.failureSummary)
            await journal(entry)
            return outcome
        }
    }
}
