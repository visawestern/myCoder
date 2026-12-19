import Foundation

/// Источник прямого запроса фиксируется до асинхронного сбора контекста.
/// При смене модели в окне меняются только назначения резервов.
package struct CapturedDirectRoute {
    package let providerID: String
    package let route: SendRoute

    package var primary: RotationTarget? {
        guard case .openAICompatible(let url, let key, let model) = route else { return nil }
        return RotationTarget(providerID: providerID, baseURL: url, apiKey: key, model: model)
    }
}

/// Model rotation in the chat's direct tool loop (owner 2026-12-13, item 5;
/// directive 2026-12-16). With an empty rotation list the same model is
/// retried with `RequestRetryPolicy` until «Stop».
extension ChatPanelView {

    /// - Input: исходный провайдер, адрес, ключ и модель хода.
    /// - Output: модели по порядку: модель хода, затем список ротации из
    ///   настроек роутера (только OpenAI-совместимые провайдеры).
    /// - What: модель без рабочего транспорта в ротацию не попадает.
    /// - Dependencies: `ModelRoutingConfiguration.rotation`, `RoleTransportResolver`.
    @MainActor
    package func directRotationTargets(primary: RotationTarget) -> [RotationTarget] {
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
