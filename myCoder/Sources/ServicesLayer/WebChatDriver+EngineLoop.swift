import Foundation

import MyCoderCore

/// Ход веб-чата остановлен событием для чата (сессия, капча, повтор вызова).
struct WebTurnStopped: Error {}

/// Состояние одного хода веб-чата между шагами движка (книга, п. 2.2).
/// Живёт в контексте `runTurn`: страница, исполнитель и карточки не
/// покидают его, движок получает только значения через почтовый ящик.
final class WebTurnLoopState {
    var responseBaseline: WebChatDriver.ResponseBaseline
    /// Что ушло на страницу последним: защита от «эха» в `awaitResponse`.
    var lastSentText: String
    let userMessage: String
    let limitStability: LimitStabilityBox
    let restartCount: RestartCountBox
    /// Счётчик «ходов с ремонтом» (книга, п. 2.4).
    let repairTurnID: String
    var kimiSwitchAttempted: Bool
    /// Директива 16.12 (книга, п. 1.2): лимит, перегрузка и пустой ответ
    /// временные; пауза растёт до 5 минут, ход прекращает только «Стоп».
    var consecutiveEmptyResponses = 0
    var quotaWaits = 0
    var overloadWaits = 0
    /// Отказ «инструментов нет» переякоривается один раз за ход.
    var refusalNudgedThisTurn = false
    /// Подсказок после таймаута ремонта за ход (как попыток переписать блок).
    var repairTimeoutHints = 0
    /// Harness-tax C3: третий одинаковый вызов подряд останавливает ход.
    var idleDetector = IdleLoopDetector()
    /// П. 1.8: сделанное за ход переносится в новую сессию.
    var actionLog = WebTurnActionLog()
    /// Картинки из read_file прикрепляются к следующему сообщению.
    var pendingImages: [(mime: String, data: Data)] = []
    /// Сигнатуры вызовов, одобренных пользователем на карточке.
    var approvedCalls: Set<String> = []
    var lastText = ""
    /// Событие, которым ход закончился вместо ответа.
    var stopEvent: WebChatEvent?
    var stopError: Error?

    /// - Input: базовая линия ответа, последнее отправленное, запрос хода,
    ///   счётчики устойчивости лимита и перезапусков, id ремонта, флаг Kimi.
    /// - Output: состояние хода.
    /// - What: собирает то, что раньше было локальными переменными цикла.
    /// - Dependencies: нет.
    init(responseBaseline: WebChatDriver.ResponseBaseline, lastSentText: String, userMessage: String,
         limitStability: LimitStabilityBox, restartCount: RestartCountBox, repairTurnID: String,
         kimiSwitchAttempted: Bool) {
        self.responseBaseline = responseBaseline
        self.lastSentText = lastSentText
        self.userMessage = userMessage
        self.limitStability = limitStability
        self.restartCount = restartCount
        self.repairTurnID = repairTurnID
        self.kimiSwitchAttempted = kimiSwitchAttempted
    }
}

extension WebChatDriver {
    /// Ключ аргумента: вызов не исполняется, модели уходит этот текст.
    static let engineRejectionKey = "__mycoder_web_rejection"
    /// Ключ аргумента: блок, который разбор не превратил в вызов (без карточки).
    static let engineIssueKey = "__mycoder_web_issue"

    /// Цикл инструментов веб-чата через общий `TurnEngine` (книга, п. 2.2):
    /// шаги, подсказки, предел шагов, одобрения до исполнения и время по
    /// этапам — у движка; страница, капча, лимиты, перезапуск сессии,
    /// карточки и исполнитель — у водителя.
    ///
    /// - Input: состояние хода (первое сообщение уже отправлено), `emit`.
    /// - Output: нет; ошибка страницы или отмена пробрасываются.
    /// - What: запускает движок дочерней задачей и отвечает на его запросы
    ///   в контексте хода; в конце отдаёт событие остановки или ошибку.
    /// - Dependencies: `WebEngineMailbox`, `engineStep`, `engineApproval`,
    ///   `engineExecute`, `handleEngineEvent`.
    func runEngineLoop(_ loop: WebTurnLoopState, emit: (WebChatEvent) -> Void) async throws {
        let mailbox = WebEngineMailbox()
        let model = config.selectedModel
        let maxIterations = Self.effectiveMaxIterations(configured: config.maxToolIterations)
        async let engineDone: Void = WebEngineMailbox.runEngine(
            mailbox: mailbox, model: model, maxIterations: maxIterations)
        for await request in mailbox.requests {
            switch request {
            case .event(let event):
                handleEngineEvent(event, loop: loop, emit: emit)
            case .step(let id, let message):
                do {
                    let step = try await engineStep(message: message, loop: loop, emit: emit)
                    mailbox.complete(id, with: .step(step))
                } catch {
                    if !(error is WebTurnStopped) { loop.stopError = error }
                    mailbox.complete(id, with: .aborted)
                }
            case .approve(let id, let call, let afterExternalRead):
                let verdict = engineApproval(call, afterExternalRead: afterExternalRead, loop: loop, emit: emit)
                mailbox.complete(id, with: .verdict(verdict))
            case .execute(let id, let call):
                let result = await engineExecute(call, loop: loop)
                mailbox.complete(id, with: .result(result))
            }
        }
        // Отмена хода обрывает чтение очереди: ждущие запросы движка получают
        // отказ, и дочерняя задача завершается.
        mailbox.close()
        await engineDone
        try Task.checkCancellation()
        if let event = loop.stopEvent {
            emit(event)
            return
        }
        if let error = loop.stopError { throw error }
    }

    /// - Input: событие движка, состояние хода, `emit`.
    /// - Output: нет.
    /// - What: переводит события движка в события чата: результат вызова,
    ///   финальный ответ, предел шагов, служебная строка.
    /// - Dependencies: `WebChatEvent`, `AppLog`.
    func handleEngineEvent(_ event: TurnEvent, loop: WebTurnLoopState, emit: (WebChatEvent) -> Void) {
        switch event {
        case .text(let text):
            loop.lastText = text
        case .toolFinished(let tool, _, let result):
            emit(.toolResult(name: tool, result: result))
        case .notice(let text):
            emit(.streaming(text))
        case .finished(let reason):
            if reason == "iteration limit" {
                AppLog.append("🛑 [WebChatDriver] iteration limit reached")
                emit(.iterationLimitReached)
            } else {
                AppLog.append("🏁 [WebChatDriver] final answer: \(loop.lastText.prefix(120))")
                emit(.final(loop.lastText))
            }
        case .toolProgress, .reasoning, .toolStarted, .usage, .externalSourceRead,
             .console, .rawEvents, .outputLimitWarning:
            break
        }
    }

    /// - Input: сообщение движка (nil — первый шаг), состояние, `emit`.
    /// - Output: принятый ответ страницы и вызовы из него.
    /// - What: отправляет сообщение (с картинками из read_file), ждёт ответ
    ///   через `awaitUsableResponse`, ремонтирует и разбирает вызовы; блоки,
    ///   которые нельзя исполнять, получают готовый текст отказа.
    /// - Dependencies: `sendPossiblyChunked`, `awaitUsableResponse`,
    ///   `WebToolCallRepairLogic.tracedRepair`, `WebToolProtocolEmulator`,
    ///   `IncompleteToolCallLogic`, `IdleLoopDetector`.
    func engineStep(message: String?, loop: WebTurnLoopState,
                    emit: (WebChatEvent) -> Void) async throws -> WebEngineStep {
        if let message {
            if message == DanglingIntentLogic.nudgeMessage {
                AppLog.append("🔁 [WebChatDriver] dangling intent: announced an action without a tool call")
                emit(.streaming("The model announced an action without a tool call; asking it to execute it…"))
            }
            // Картинки уходят до текста результатов: загрузчик вендора
            // привязывает настоящие байты к этому сообщению.
            for image in loop.pendingImages {
                _ = try? await bridge.attachImageToComposer(data: image.data, mime: image.mime)
                await bridge.wait(ms: 500)
            }
            loop.pendingImages = []
            loop.responseBaseline = try await sendPossiblyChunked(message, emit: emit)
            loop.lastSentText = message
        }
        while true {
            let response = try await awaitUsableResponse(loop: loop, emit: emit)
            let repair = await WebToolCallRepairLogic.tracedRepair(
                responseText: response, finishReason: nil, context: .webDriver(
                    sessionID: consoleSessionID, model: config.selectedModel, turnID: loop.repairTurnID,
                    stats: repairStats))
            let hasCalls = !repair.calls.isEmpty || !WebToolProtocolEmulator.isFinalResponse(response)
            guard hasCalls else {
                // Ремонт не успел, а битого блока нет: модель просят повторить
                // вызов, а не принимают прозу за ответ.
                if repair == .timedOut, loop.repairTimeoutHints < 2,
                   WebToolProtocolEmulator.malformedToolBlockFeedback(from: response) == nil {
                    loop.repairTimeoutHints += 1
                    let hint = ToolCallRepairTrace.timeoutHint + "\n"
                    loop.responseBaseline = try await sendPossiblyChunked(hint, emit: emit)
                    loop.lastSentText = hint
                    continue
                }
                return WebEngineStep(text: response, calls: [])
            }
            return WebEngineStep(text: response, calls: try engineCalls(
                in: response, repaired: repair.calls, loop: loop))
        }
    }

    /// - Input: ответ, вызовы ремонта, состояние хода.
    /// - Output: вызовы для движка; блок без разбора и обрезанный вызов
    ///   несут готовый текст отказа вместо исполнения.
    /// - What: разбор с проблемами, учёт обрезки и остановка повтора (C3)
    ///   до исполнения третьего одинакового вызова.
    /// - Dependencies: `WebToolProtocolEmulator.parseToolCallsWithIssues`,
    ///   `IncompleteToolCallLogic.hasUnclosedObject`, `IdleLoopDetector`.
    func engineCalls(in response: String, repaired: [WebToolCall],
                     loop: WebTurnLoopState) throws -> [NativeToolCall] {
        let parsed = WebToolProtocolEmulator.parseToolCallsWithIssues(
            from: response, modelID: config.selectedModel, providerID: config.vendor.id)
        let calls = repaired.isEmpty ? parsed.calls : repaired
        let issues = repaired.isEmpty ? parsed.issues : []
        let unclosedObject = IncompleteToolCallLogic.hasUnclosedObject(in: response)
        for call in calls where !unclosedObject && call.arguments["__mycoder_truncated"] == nil {
            if loop.idleDetector.observe(call) {
                AppLog.append("🛑 [WebChatDriver] idle loop: '\(call.name)' repeated 3x, stopping")
                loop.stopEvent = .idleLoopStopped(tool: call.name)
                throw WebTurnStopped()
            }
        }
        var result: [NativeToolCall] = issues.map { issue in
            AppLog.append("⚠️ [WebChatDriver] malformed block for '\(issue.toolName)': \(issue.reason)")
            let text = "error: malformed tool call — \(issue.reason). Nothing was executed. Re-emit the COMPLETE call with valid JSON."
            return NativeToolCall(id: UUID().uuidString, name: issue.toolName, arguments: NativeToolCall.jsonArguments(
                [Self.engineRejectionKey: text, Self.engineIssueKey: "1"]))
        }
        for call in calls {
            var arguments = call.arguments
            // Метку обрезки разбора движок принял бы за битый JSON всей группы;
            // отказ уходит своим текстом по каждому вызову, как и раньше.
            let truncated = arguments.removeValue(forKey: "__mycoder_truncated") == "1"
            // Обрезанный посреди JSON вызов не исполняется: мусорные аргументы
            // не должны дойти до проекта (аудит 2026-09-08, Qwen).
            if unclosedObject || truncated {
                arguments[Self.engineRejectionKey] = "Your tool call was cut off mid-JSON before it reached the host. Re-emit the COMPLETE block in the exact taught form (```tool fenced JSON with name and args) and wait for its result."
            }
            result.append(NativeToolCall(id: UUID().uuidString, name: call.name,
                                         arguments: NativeToolCall.jsonArguments(arguments)))
        }
        return result
    }
}
