import Foundation

import MyCoderCore
import MyCoderStorage
extension AppActionRouter {
    /// Заказчик отдаёт задание; CEO готовит ТЗ и ждёт утверждения.
    /// - Input: `params` — [String: Any], `controller` — режим CEO окна.
    /// - Output: [String: Any]
    /// - What: Заказчик отдаёт задание; CEO готовит ТЗ и ждёт утверждения.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoSubmitTask(params: [String: Any], controller: CEOModeController) async throws -> [String: Any] {
        let task = try requireString("task", params)
        let projectPath = params["projectPath"] as? String ?? appStateToolDirectory()
        try await controller.submitTask(task, projectPath: projectPath)
        return controller.dictionary()
    }

    /// REST-действие ceo.spec: возвращает текущее состояние (ТЗ, план) режима CEO.
    ///
    /// - Input: `controller` — режим CEO окна.
    /// - Output: [String: Any] — словарь снапшота CEO.
    /// - What: Отдаёт dictionary() контроллера без изменения состояния.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoSpec(controller: CEOModeController) -> [String: Any] {
        controller.dictionary()
    }

    /// Утверждение ТЗ: цикл идёт в фоне, ответ — сразу (`phase: running`).
    /// Клиент опрашивает `ceo.state`; ошибка цикла видна в `lastError`.
    /// Повторный вызов во время прогона второй цикл не запускает.
    /// - Input: `controller` — режим CEO окна.
    /// - Output: [String: Any]
    /// - What: Утверждение ТЗ: цикл идёт в фоне, ответ — сразу (`phase: running`). Клиент опрашивает `ceo.state`; ошибка цикла видна в `lastError`. Повторный вызов во время прогона второй цикл не запускает.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoAcceptSpec(controller: CEOModeController) async throws -> [String: Any] {
        if let run = controller.startAcceptSpec() {
            launchCEORun(run, on: controller)
        }
        return controller.dictionary()
    }

    /// REST-действие ceo.feedback: передаёт обратную связь заказчика в чат текущего модуля.
    ///
    /// - Input: params — обязательное поле text; `controller` — режим CEO окна.
    /// - Output: [String: Any] — состояние режима CEO после отправки.
    /// - What: Проверяет text через requireString, вызывает provideFeedback и возвращает словарь состояния; бросает ошибку при отсутствии text или сбое отправки.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`, requireString
    package func ceoFeedback(params: [String: Any], controller: CEOModeController) async throws -> [String: Any] {
        let text = try requireString("text", params)
        try await controller.provideFeedback(text)
        return controller.dictionary()
    }

    /// REST-действие ceo.pause: ставит режим CEO на паузу.
    ///
    /// - Input: `controller` — режим CEO окна.
    /// - Output: [String: Any] — состояние режима CEO.
    /// - What: Вызывает pause() контроллера (только из фазы running) и возвращает словарь состояния.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoPause(controller: CEOModeController) -> [String: Any] {
        controller.pause()
        return controller.dictionary()
    }

    /// Продолжение после паузы — так же в фоне, без ожидания всего цикла.
    /// - Input: `controller` — режим CEO окна.
    /// - Output: [String: Any]
    /// - What: Продолжение после паузы — так же в фоне, без ожидания всего цикла.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoResume(controller: CEOModeController) async throws -> [String: Any] {
        if let run = controller.startResume() {
            launchCEORun(run, on: controller)
        }
        return controller.dictionary()
    }

    /// REST-действие ceo.stop: останавливает режим CEO и сбрасывает состояние.
    ///
    /// - Input: `controller` — режим CEO окна.
    /// - Output: [String: Any] — состояние режима (idle).
    /// - What: Вызывает stop() контроллера и возвращает словарь состояния.
    /// - Dependencies: `controller` — режим CEO из `AppUIServices`
    package func ceoStop(controller: CEOModeController) -> [String: Any] {
        controller.stop()
        return controller.dictionary()
    }

    /// - Input: `action` — имя ceo-действия; `params` — его параметры;
    ///   `controller` — режим CEO из `AppUIServices` состояния приложения.
    /// - Output: ответ соответствующего обработчика.
    /// - What: маршрутизирует `ceo.*` действия (кроме одобрений) на
    ///   обработчики этого файла; незнакомое действие — failed.
    /// - Dependencies: обработчики `ceo*` этого расширения.
    package func ceoAction(action: String, params: [String: Any],
                           controller: CEOModeController) async throws -> [String: Any] {
        switch action {
        case "ceo.submitTask": return try await ceoSubmitTask(params: params, controller: controller)
        case "ceo.state": return ceoSpec(controller: controller)
        case "ceo.acceptSpec": return try await ceoAcceptSpec(controller: controller)
        case "ceo.feedback": return try await ceoFeedback(params: params, controller: controller)
        case "ceo.pause": return ceoPause(controller: controller)
        case "ceo.resume": return try await ceoResume(controller: controller)
        case "ceo.stop": return ceoStop(controller: controller)
        default: throw AppActionError.failed("unhandled ceo action \(action)")
        }
    }

    /// Разрешает ожидающее одобрение инструмента без GUI (CEO/REST-путь).
    /// - Input: `params` — [String: Any], `appState` — состояние приложения.
    /// - Output: [String: Any]
    /// - What: Разрешает ожидающее одобрение инструмента без GUI (CEO/REST-путь).
    /// - Dependencies: `AppEnvironment.approvals`
    package func ceoResolveApproval(params: [String: Any], appState: AppState) -> [String: Any] {
        guard let id = params["id"] as? String else {
            return ["ok": false, "error": "id required"]
        }
        let approved = params["approved"] as? Bool ?? false
        let approvals = appState.environment.approvals
        Task { @MainActor in
            approvals.resolve(id: id, approved: approved)
        }
        return ["ok": true, "id": id, "approved": approved]
    }

    /// Отдельная задача прогона: HTTP-ответ не ждёт модулей (до 180 с каждый).
    /// Ошибки уже записаны контроллером в снапшот (`.paused` + `lastError`).
    /// - Input: `run` — CEOModeController.Run, `controller` — CEOModeController
    /// - Output: нет
    /// - What: Отдельная задача прогона: HTTP-ответ не ждёт модулей (до 180 с каждый). Ошибки уже записаны контроллером в снапшот (`.paused` + `lastError`).
    /// - Dependencies: `CEOModeController`, `Run`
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
