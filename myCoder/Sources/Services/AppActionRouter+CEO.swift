import Foundation

/// DI-шов для REST-действий CEO: прод — общий контроллер, тесты — свой.
enum CEORouterRuntime {
    static var controller: CEOModeController = .shared
}

extension AppActionRouter {
    /// Заказчик отдаёт задание; CEO готовит ТЗ и ждёт утверждения.
    func ceoSubmitTask(params: [String: Any]) async throws -> [String: Any] {
        let task = try requireString("task", params)
        let projectPath = params["projectPath"] as? String ?? appStateToolDirectory()
        try await CEORouterRuntime.controller.submitTask(task, projectPath: projectPath)
        return CEORouterRuntime.controller.dictionary()
    }

    func ceoSpec() -> [String: Any] {
        CEORouterRuntime.controller.dictionary()
    }

    func ceoAcceptSpec() async throws -> [String: Any] {
        try await CEORouterRuntime.controller.acceptSpec()
        return CEORouterRuntime.controller.dictionary()
    }

    func ceoFeedback(params: [String: Any]) async throws -> [String: Any] {
        let text = try requireString("text", params)
        try await CEORouterRuntime.controller.provideFeedback(text)
        return CEORouterRuntime.controller.dictionary()
    }

    func ceoPause() -> [String: Any] {
        CEORouterRuntime.controller.pause()
        return CEORouterRuntime.controller.dictionary()
    }

    func ceoResume() async throws -> [String: Any] {
        try await CEORouterRuntime.controller.resume()
        return CEORouterRuntime.controller.dictionary()
    }

    func ceoStop() -> [String: Any] {
        CEORouterRuntime.controller.stop()
        return CEORouterRuntime.controller.dictionary()
    }

    /// Разрешает ожидающее одобрение инструмента без GUI (CEO/REST-путь).
    func ceoResolveApproval(params: [String: Any]) -> [String: Any] {
        guard let id = params["id"] as? String else {
            return ["ok": false, "error": "id required"]
        }
        let approved = params["approved"] as? Bool ?? false
        Task { @MainActor in
            ToolApprovalCenter.shared.resolve(id: id, approved: approved)
        }
        return ["ok": true, "id": id, "approved": approved]
    }

    private func appStateToolDirectory() -> String {
        AppActionRouter.homeDirectory.path
    }
}
