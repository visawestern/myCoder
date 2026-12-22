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
package struct ToolCallRepairService: Sendable {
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

    /// - Input: internal completion; tests supply a synthetic result or timeout.
    /// - Output: ремонт для `TurnEngine`.
    /// - What: передаёт исход ремонта со сведениями о таймауте в текстовый ход движка.
    /// - Dependencies: `ChatTurnToolCallRepairer`, `repair`.
    package func engineRepairer(
        completeInternal: @escaping @Sendable ([DirectChatMessage]) async throws -> String = {
            try await WebToolCallRepairLogic.internalModelCompletion($0)
        }
    ) -> some TurnToolCallRepairing & Sendable {
        EngineRepairer(service: self, completeInternal: completeInternal)
    }

    private struct EngineRepairer: TurnToolCallRepairing, Sendable {
        let service: ToolCallRepairService
        let completeInternal: @Sendable ([DirectChatMessage]) async throws -> String

        /// - Input: first stream receipt for this turn.
        /// - Output: none.
        /// - What: retains the existing requested-model cohort.
        /// - Dependencies: ToolCallRepairStats.
        func turnStarted() async {
            let context = service.context
            await context.stats.recordStartedTurn(model: context.model, turnID: context.turnID)
        }

        /// - Input: verified responding provider and model.
        /// - Output: none.
        /// - What: counts actual responders independently of repair.
        /// - Dependencies: ToolCallRepairStats.
        func observedResponse(from source: ToolCallRepairSource) async {
            let context = service.context
            await context.stats.recordObservedResponse(from: source, turnID: context.turnID)
        }

        /// - Input: reply and context without a verified origin.
        /// - Output: existing repair result.
        /// - What: preserves the original route and fallback.
        /// - Dependencies: ToolCallRepairService.
        func repair(response: String, finishReason: String?, conversation: [DirectChatMessage])
            async -> (calls: [WebToolCall], timedOut: Bool) {
            await service.repair(response: response, finishReason: finishReason,
                                 conversation: conversation, completeInternal: completeInternal)
        }

        /// - Input: reply, context and verified origin for this response.
        /// - Output: existing repair result.
        /// - What: attaches only diagnostic attribution.
        /// - Dependencies: ToolCallRepairService.
        func repair(response: String, finishReason: String?, conversation: [DirectChatMessage],
                    source: ToolCallRepairSource?) async -> (calls: [WebToolCall], timedOut: Bool) {
            await service.repair(response: response, finishReason: finishReason,
                                 conversation: conversation, source: source, completeInternal: completeInternal)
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
        source: ToolCallRepairSource? = nil,
        completeInternal: ([DirectChatMessage]) async throws -> String = WebToolCallRepairLogic.internalModelCompletion
    ) async -> (calls: [WebToolCall], timedOut: Bool) {
        let context = self.context.attributed(to: source)
        let internalOutcome = await WebToolCallRepairLogic.tracedRepair(
            responseText: response, finishReason: finishReason, context: context, completion: completeInternal)
        // A stopped internal repair must not dispatch a second model.
        guard !Task.isCancelled else { return ([], false) }
        if !internalOutcome.calls.isEmpty { return (internalOutcome.calls, false) }
        let roleOutcome = await roleRepair(response: response, finishReason: finishReason,
                                           conversation: conversation, source: source)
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
    package func roleRepair(response: String, finishReason: String?, conversation: [DirectChatMessage],
                            source: ToolCallRepairSource? = nil) async -> ToolCallRepairOutcome {
        let context = self.context.attributed(to: source)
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
