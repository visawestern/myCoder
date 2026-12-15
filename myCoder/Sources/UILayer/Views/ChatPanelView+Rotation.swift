import Foundation

/// Model rotation in the chat's direct tool loop (owner 2026-12-13, item 5).
/// With an empty rotation list the old behaviour stays: the same model with
/// `RequestRetryPolicy` retries.
extension ChatPanelView {

    /// - Input: адрес, ключ и модель хода.
    /// - Output: модели по порядку: модель хода, затем список ротации из
    ///   настроек роутера (только OpenAI-совместимые провайдеры).
    /// - What: модель без рабочего транспорта в ротацию не попадает.
    /// - Dependencies: `ModelRoutingConfiguration.rotation`, `RoleTransportResolver`.
    @MainActor
    package func directRotationTargets(baseURL: String, apiKey: String?, model: String) -> [RotationTarget] {
        let primary = RotationTarget(providerID: appState.selectedProviderID, baseURL: baseURL, apiKey: apiKey, model: model)
        let rotation = appState.modelRoutingConfiguration.rotation
        guard !rotation.isEmpty else { return [primary] }
        let context = appState.roleTransportContext()
        let resolved = rotation.compactMap { assignment -> RotationTarget? in
            guard case .openAICompatible(let url, let key, let name) = RoleTransportResolver.kind(for: assignment, context: context) else {
                return nil
            }
            return RotationTarget(providerID: assignment.providerID, baseURL: url, apiKey: key, model: name)
        }
        return ModelRotationRunner.targets(primary: primary, rotation: resolved)
    }

    /// One model request of the tool loop, with rotation when there is a list.
    ///
    /// - Input: модели ротации, сообщения, id ответа, части таймлайна
    ///   (строка о смене модели добавляется в них), активная модель.
    /// - Output: ответ модели; `activeModel` — модель, которая ответила.
    /// - What: при лимите — сразу следующая модель и строка «модель X упёрлась
    ///   в лимит, продолжаю на Y»; все в лимите — ждёт ближайший сброс.
    /// - Dependencies: `ModelRotationRunner`, `streamDirectChat`, `RequestRetryPolicy`.
    package func streamDirectChatRotating(targets: [RotationTarget],
                                  messages: [DirectChatMessage],
                                  assistantID: String,
                                  sessionID: String?,
                                  timelineParts: inout [MessagePartContent],
                                  activeModel: inout String) async throws -> DirectChatResult {
        guard targets.count > 1 else {
            // No rotation list: the old path, same model with retries.
            let parts = timelineParts
            let model = targets.first?.model ?? activeModel
            return try await RequestRetryPolicy.withRetries(onRetry: { notice in
                // Повтор виден сразу и в трёх местах: статус рядом с
                // «Генерация...», строка консоли и заметка ПРЯМО в сообщении
                // чата (owner 2026-12-15: лимиты исчерпаны, а в чате пусто).
                await ChatConsoleLog.record(sessionID, "⚠︎ " + notice.text)
                if let sessionID {
                    await MainActor.run {
                        GenerationLogStore.shared.setStatus(sessionID: sessionID, "⚠︎ " + notice.text)
                        self.messageStore.update(id: assistantID) { msg in
                            msg.parts = AssistantTurnPartsLogic.upsertRetryNote(
                                msg.parts, text: "⚠︎ " + notice.text)
                        }
                    }
                }
            }) {
                try await streamDirectChat(
                    baseURL: targets.first?.baseURL ?? "", apiKey: targets.first?.apiKey, model: model,
                    messages: messages, parameters: ModelCallParametersStore.parameters(for: model),
                    assistantID: assistantID, timelineParts: parts
                )
            }
        }
        var runner = ModelRotationRunner(targets: targets)
        let orchestrated = await MainActor.run { appState.effectiveContextMode == .orchestrator }
        if orchestrated { runner.advisor = { target, error in await Self.orchestratorAdvice(model: target.model, error: error) } }
        var notes: [MessagePartContent] = []
        let parts = timelineParts
        let outcome = try await runner.run(onEvent: { event in
            notes.append(.orchestratorNote(Self.rotationNote(event)))
            if case .switched(let from, _, let reason) = event {
                let note = Self.rotationNote(event)
                Task { @MainActor in
                    self.appState.recordRouteJournalEntry(TurnRouteJournalEntry(
                        id: UUID().uuidString, sessionID: sessionID, role: .execution,
                        assignment: ModelAssignment(providerID: from.providerID, modelID: from.model),
                        startedAt: Date(), finishedAt: Date(), inputArtifacts: [],
                        result: nil, usage: nil, rawResponses: nil,
                        error: reason == .limit ? "limit: \(note)" : note
                    ))
                }
            }
        }, operation: { target in
            try await streamDirectChat(
                baseURL: target.baseURL, apiKey: target.apiKey, model: target.model,
                messages: messages, parameters: ModelCallParametersStore.parameters(for: target.model),
                assistantID: assistantID, timelineParts: parts + notes
            )
        })
        timelineParts.append(contentsOf: notes)
        activeModel = outcome.target.model
        return outcome.value
    }

    /// - Input: событие ротации. - Output: строка для чата на языке интерфейса.
    /// - What: «модель X упёрлась в лимит, продолжаю на Y» и ожидание сброса.
    /// - Dependencies: `L.t`.
    package static func rotationNote(_ event: RotationEvent) -> String {
        switch event {
        case .switched(let from, let to, let reason):
            let key: String
            switch reason {
            case .limit: key = "Model %@ hit its limit, continuing on %@"
            case .failing: key = "Model %@ keeps failing, continuing on %@"
            case .broken: key = "Model %@ refused the request, continuing on %@"
            }
            return L.t(key, from.model, to.model)
        case .waiting(let until):
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            return L.t("All models are at their limit, waiting until %@", formatter.string(from: until))
        }
    }

    /// Orchestrator decides on an unclear failure: retry the same model or switch.
    ///
    /// - Input: модель и текст ошибки.
    /// - Output: совет или nil (нет ответа — решают правила).
    /// - What: короткий вопрос внутренней модели оркестратора.
    /// - Dependencies: `InternalModelRunner.completeDetailed`, `RotationAdviceParser`.
    package static func orchestratorAdvice(model: String, error: String) async -> RotationAdvice? {
        let prompt = """
        A coding model "\(model)" failed a request with this error:
        \(error.prefix(800))
        Should the turn retry the same model (temporary problem) or switch to the next model in the rotation list (the model is down, limited or broken)?
        Answer with one word: RETRY or SWITCH.
        """
        let completion = try? await InternalModelRunner.completeDetailed(
            messages: [DirectChatMessage(role: "user", content: prompt)], timeout: 60, rounds: 1
        )
        return RotationAdviceParser.parse(completion?.text ?? "")
    }
}

/// Reads the orchestrator's one-word answer.
package enum RotationAdviceParser {
    /// - Input: ответ модели. - Output: совет или nil.
    /// - What: ищет SWITCH/RETRY; оба или ни одного — nil. - Dependencies: нет.
    package static func parse(_ text: String) -> RotationAdvice? {
        let upper = text.uppercased()
        let wantsSwitch = upper.contains("SWITCH")
        let wantsRetry = upper.contains("RETRY")
        if wantsSwitch == wantsRetry { return nil }
        return wantsSwitch ? .switchModel : .retry
    }
}
