import Foundation

/// Model rotation in the chat's direct tool loop (owner 2026-12-13, item 5;
/// directive 2026-12-16). With an empty rotation list the same model is
/// retried with `RequestRetryPolicy` until «Stop».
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
    ///   в лимит, продолжаю на Y»; все недоступны — ждёт ближайшую 5-минутную
    ///   проверку. Повторы бесконечны, прекращает их только «Стоп» (п. 1.2/1.8
    ///   книги улучшений); слишком большой запрос уходит повторно с меньшим
    ///   max_tokens.
    /// - Dependencies: `ModelRotationRunner`, `streamDirectChat`, `RequestRetryPolicy`,
    ///   `RequestParameterFixes`, `reportRetry`.
    package func streamDirectChatRotating(targets: [RotationTarget],
                                  messages: [DirectChatMessage],
                                  assistantID: String,
                                  sessionID: String?,
                                  timelineParts: inout [MessagePartContent],
                                  activeModel: inout String,
                                  nativeTools: [[String: Any]]? = nil,
                                  onStreamUpdate: (@MainActor (DirectChatStreamUpdate) -> Void)? = nil) async throws -> DirectChatResult {
        let fixes = RequestParameterFixes()
        guard targets.count > 1 else {
            // No rotation list: the same model, retried until «Stop».
            let parts = timelineParts
            let model = targets.first?.model ?? activeModel
            return try await RequestRetryPolicy.withRetries(retryNow: retryNowSignal, onRetry: { notice in
                await self.reportRetry("⚠︎ " + notice.text, sessionID: sessionID, assistantID: assistantID)
            }) {
                do {
                    return try await streamDirectChat(
                        baseURL: targets.first?.baseURL ?? "", apiKey: targets.first?.apiKey, model: model,
                        messages: messages, parameters: fixes.parameters(for: model),
                        assistantID: assistantID, timelineParts: parts,
                        nativeTools: nativeTools, onStreamUpdate: onStreamUpdate
                    )
                } catch {
                    if ModelRotationLogic.classify(error) == .oversizedRequest, fixes.reduce(model: model) {
                        await ChatConsoleLog.record(sessionID, Self.rotationNote(.requestReduced(
                            target: targets.first ?? RotationTarget(providerID: "", baseURL: "", apiKey: nil, model: model))))
                    }
                    throw error
                }
            }
        }
        var runner = ModelRotationRunner(targets: targets)
        runner.retryNow = retryNowSignal
        runner.reduceRequest = { target in fixes.reduce(model: target.model) }
        let orchestrated = await MainActor.run { appState.effectiveContextMode == .orchestrator }
        if orchestrated { runner.advisor = { target, error in await Self.orchestratorAdvice(model: target.model, error: error) } }
        var notes: [MessagePartContent] = []
        var waitingNoteIndex: Int?
        let parts = timelineParts
        let outcome = try await runner.run(onEvent: { event in
            let note = Self.rotationNote(event)
            Task { await self.reportRetry(note, sessionID: sessionID, assistantID: nil) }
            switch event {
            case .switched(let from, _, let reason):
                notes.append(.orchestratorNote(note))
                Task { @MainActor in
                    self.appState.recordRouteJournalEntry(TurnRouteJournalEntry(
                        id: UUID().uuidString, sessionID: sessionID, role: .execution,
                        assignment: ModelAssignment(providerID: from.providerID, modelID: from.model),
                        startedAt: Date(), finishedAt: Date(), inputArtifacts: [],
                        result: nil, usage: nil, rawResponses: nil,
                        error: reason == .limit ? "limit: \(note)" : note
                    ))
                }
            case .waiting:
                // Одна строка ожидания в чате, а не новая каждые 5 минут за ночь.
                if let index = waitingNoteIndex {
                    notes[index] = .orchestratorNote(note)
                } else {
                    waitingNoteIndex = notes.count
                    notes.append(.orchestratorNote(note))
                }
            case .claimedReset, .requestReduced, .retrying:
                break
            }
        }, operation: { target in
            try await streamDirectChat(
                baseURL: target.baseURL, apiKey: target.apiKey, model: target.model,
                messages: messages, parameters: fixes.parameters(for: target.model),
                assistantID: assistantID, timelineParts: parts + notes,
                nativeTools: nativeTools, onStreamUpdate: onStreamUpdate
            )
        })
        timelineParts.append(contentsOf: notes)
        activeModel = outcome.target.model
        return outcome.value
    }

    /// - Input: строка о повторе, id сессии, id ответа (nil — без заметки в сообщении).
    /// - Output: нет.
    /// - What: повтор виден сразу и в трёх местах: строка консоли, статус рядом
    ///   с «Генерация...» и заметка ПРЯМО в сообщении чата (owner 2026-12-15:
    ///   лимиты исчерпаны, а в чате пусто).
    /// - Dependencies: `ChatConsoleLog`, `GenerationLogStore`, `AssistantTurnPartsLogic`.
    package func reportRetry(_ text: String, sessionID: String?, assistantID: String?) async {
        await ChatConsoleLog.record(sessionID, text)
        guard let sessionID else { return }
        await MainActor.run {
            GenerationLogStore.shared.setStatus(sessionID: sessionID, text)
            if let assistantID {
                self.messageStore.update(id: assistantID) { msg in
                    msg.parts = AssistantTurnPartsLogic.upsertRetryNote(msg.parts, text: text)
                }
            }
        }
    }

    /// - Input: событие ротации. - Output: строка для чата на языке интерфейса.
    /// - What: «модель X упёрлась в лимит, продолжаю на Y», ожидание проверки,
    ///   заявленный провайдером сброс (не используется), уменьшенный запрос,
    ///   повтор той же модели.
    /// - Dependencies: `L.t`, `ModelRotationLogic.humanDuration`.
    package static func rotationNote(_ event: RotationEvent, now: Date = Date()) -> String {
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
            formatter.timeStyle = .medium
            return L.t("All models are unavailable, next check at %@", formatter.string(from: until))
        case .claimedReset(let target, let at):
            return L.t("Model %@: provider says the limit resets in %@ (not used, checking every 5 min)",
                       target.model, ModelRotationLogic.humanDuration(at.timeIntervalSince(now)))
        case .requestReduced(let target):
            return L.t("Model %@ rejected the request size, resending with a smaller max_tokens", target.model)
        case .retrying(let target, let attempt, let delay, let error):
            return L.t("Model %@: %@ — attempt %@ in %@ s", target.model, error, String(attempt), String(Int(delay.rounded())))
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
