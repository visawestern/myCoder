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
extension AppState {

    /// - Input: исходный провайдер, адрес, ключ и модель хода.
    /// - Output: модели по порядку: модель хода, затем список ротации из
    ///   настроек роутера (только OpenAI-совместимые провайдеры).
    /// - What: модель без рабочего транспорта в ротацию не попадает.
    /// - Dependencies: `ModelRoutingConfiguration.rotation`, `RoleTransportResolver`.
    @MainActor
    package func directRotationTargets(primary: RotationTarget) -> [RotationTarget] {
        let rotation = modelRoutingConfiguration.rotation
        guard !rotation.isEmpty else { return [primary] }
        let context = roleTransportContext()
        let resolved = rotation.compactMap { assignment -> RotationTarget? in
            guard case .openAICompatible(let url, let key, let name) = RoleTransportResolver.kind(for: assignment, context: context) else {
                return nil
            }
            return RotationTarget(providerID: assignment.providerID, baseURL: url, apiKey: key, model: name)
        }
        return ModelRotationRunner.targets(primary: primary, rotation: resolved)
    }
}
