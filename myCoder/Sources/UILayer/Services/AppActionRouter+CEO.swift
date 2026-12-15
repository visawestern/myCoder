import Foundation

import MyCoderCore
import MyCoderStorage
/// DI-шов для REST-действий CEO: прод — общий контроллер, тесты — свой.
@MainActor
package enum CEORouterRuntime {
    package static var controller: CEOModeController = .shared
}

extension AppActionRouter {
    /// Заказчик отдаёт задание; CEO готовит ТЗ и ждёт утверждения.
    package func ceoSubmitTask(params: [String: Any]) async throws -> [String: Any] {
        let task = try requireString("task", params)
        let projectPath = params["projectPath"] as? String ?? appStateToolDirectory()
        try await CEORouterRuntime.controller.submitTask(task, projectPath: projectPath)
        return CEORouterRuntime.controller.dictionary()
    }

    /// REST-действие ceo.spec: возвращает текущее состояние (ТЗ, план) режима CEO.
    ///
    /// - Input: нет
    /// - Output: [String: Any] — словарь снапшота CEO.
    /// - What: Отдаёт dictionary() общего контроллера без изменения состояния.
    /// - Dependencies: CEORouterRuntime.controller
    package func ceoSpec() -> [String: Any] {
        CEORouterRuntime.controller.dictionary()
    }

    /// Утверждение ТЗ: цикл идёт в фоне, ответ — сразу (`phase: running`).
    /// Клиент опрашивает `ceo.state`; ошибка цикла видна в `lastError`.
    /// Повторный вызов во время прогона второй цикл не запускает.
    package func ceoAcceptSpec() async throws -> [String: Any] {
        let controller = CEORouterRuntime.controller
        if let run = controller.startAcceptSpec() {
            launchCEORun(run, on: controller)
        }
        return controller.dictionary()
    }

    /// REST-действие ceo.feedback: передаёт обратную связь заказчика в чат текущего модуля.
    ///
    /// - Input: params — обязательное поле text.
    /// - Output: [String: Any] — состояние режима CEO после отправки.
    /// - What: Проверяет text через requireString, вызывает provideFeedback и возвращает словарь состояния; бросает ошибку при отсутствии text или сбое отправки.
    /// - Dependencies: CEORouterRuntime.controller, requireString
    package func ceoFeedback(params: [String: Any]) async throws -> [String: Any] {
        let text = try requireString("text", params)
        try await CEORouterRuntime.controller.provideFeedback(text)
        return CEORouterRuntime.controller.dictionary()
    }

    /// REST-действие ceo.pause: ставит режим CEO на паузу.
    ///
    /// - Input: нет
    /// - Output: [String: Any] — состояние режима CEO.
    /// - What: Вызывает pause() контроллера (только из фазы running) и возвращает словарь состояния.
    /// - Dependencies: CEORouterRuntime.controller
    package func ceoPause() -> [String: Any] {
        CEORouterRuntime.controller.pause()
        return CEORouterRuntime.controller.dictionary()
    }

    /// Продолжение после паузы — так же в фоне, без ожидания всего цикла.
    package func ceoResume() async throws -> [String: Any] {
        let controller = CEORouterRuntime.controller
        if let run = controller.startResume() {
            launchCEORun(run, on: controller)
        }
        return controller.dictionary()
    }

    /// REST-действие ceo.stop: останавливает режим CEO и сбрасывает состояние.
    ///
    /// - Input: нет
    /// - Output: [String: Any] — состояние режима (idle).
    /// - What: Вызывает stop() контроллера и возвращает словарь состояния.
    /// - Dependencies: CEORouterRuntime.controller
    package func ceoStop() -> [String: Any] {
        CEORouterRuntime.controller.stop()
        return CEORouterRuntime.controller.dictionary()
    }

    /// Разрешает ожидающее одобрение инструмента без GUI (CEO/REST-путь).
    package func ceoResolveApproval(params: [String: Any]) -> [String: Any] {
        guard let id = params["id"] as? String else {
            return ["ok": false, "error": "id required"]
        }
        let approved = params["approved"] as? Bool ?? false
        Task { @MainActor in
            ToolApprovalCenter.shared.resolve(id: id, approved: approved)
        }
        return ["ok": true, "id": id, "approved": approved]
    }

    /// Отдельная задача прогона: HTTP-ответ не ждёт модулей (до 180 с каждый).
    /// Ошибки уже записаны контроллером в снапшот (`.paused` + `lastError`).
    private func launchCEORun(_ run: CEOModeController.Run, on controller: CEOModeController) {
        Task { @MainActor in
            try? await controller.execute(run)
        }
    }

    /// Путь по умолчанию для проекта задачи CEO.
    ///
    /// - Input: нет
    /// - Output: String — путь домашнего каталога приложения.
    /// - What: Возвращает AppActionRouter.homeDirectory.path; используется, если projectPath не передан.
    /// - Dependencies: AppActionRouter.homeDirectory
    private func appStateToolDirectory() -> String {
        AppActionRouter.homeDirectory.path
    }
}
