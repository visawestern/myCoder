import Foundation

import MyCoderCore

extension WebChatDriver {
    /// Одобрение вызова для движка (книга, п. 2.2): граница проекта и
    /// уровень доступа, карточка Allow/Deny с ожиданием вердикта и проверка
    /// аргументов — те же, что были в цикле водителя.
    ///
    /// - Input: вызов, признак внешнего чтения в ходе, состояние, `emit`.
    /// - Output: вердикт; при отказе — честный текст для модели.
    /// - What: блок без разбора и обрезанный вызов отклоняются готовым
    ///   текстом; запрещённое — причиной гейта; спорное — карточкой (отказ
    ///   и таймаут дают отказ); недопустимые аргументы — текстом проверки.
    /// - Dependencies: `WebToolAccessGate.permission`,
    ///   `WebChatApprovalRequestLogic.make`, `WebToolApprovalBox`,
    ///   `WebToolProtocolEmulator.validate`, `LiveMCPRuntime`.
    func engineApproval(_ call: WebEngineCall, afterExternalRead: Bool, loop: WebTurnLoopState,
                        emit: (WebChatEvent) -> Void) -> TurnApprovalVerdict {
        var arguments = call.arguments
        if let rejection = arguments.removeValue(forKey: Self.engineRejectionKey) {
            // Блок, который разбор не превратил в вызов, карточки не имел и
            // раньше: модели уходит только результат с ошибкой.
            if arguments.removeValue(forKey: Self.engineIssueKey) == nil {
                emit(.toolCall(WebToolCall(name: call.name, arguments: arguments)))
            }
            return .deny(reason: rejection)
        }
        let toolCall = WebToolCall(name: call.name, arguments: arguments)
        emit(.toolCall(toolCall))
        // П. 8.2: после внешнего чтения хода мутации — только с одобрения.
        let externalRead = afterExternalRead
            || ((executor as? ProjectWebToolExecutor)?.untrustedSources.hasExternalRead ?? false)
        switch WebToolAccessGate.permission(for: toolCall, accessLevel: accessLevel,
                                            projectRoot: projectRoot, afterExternalRead: externalRead) {
        case .blocked(let reason):
            return .deny(reason: reason)
        case .requireApproval:
            // Ask the user and WAIT for the verdict (bounded by
            // approvalWaitSeconds). Deny/timeout → an honest tool_result goes
            // back to the model so it can adapt.
            let request = WebChatApprovalRequestLogic.make(call: toolCall, projectRoot: projectRoot,
                                                           accessLevel: accessLevel)
            approvalBox?.post(request)
            emit(.approvalRequest(request))
            guard approvalBox?.awaitAnswer(timeoutSeconds: approvalWaitSeconds) ?? false else {
                return .deny(reason: "User declined execution of \(call.name) (or the approval timed out). Propose an alternative or continue without this step.")
            }
            // F4: the user verdict travels into the executor — a plain
            // execute() would re-fire the gate and block the approved call.
            loop.approvedCalls.insert(IdleLoopDetector.signature(of: toolCall))
            return .allow
        case .allow:
            break
        }
        // MCP-тул живого рантайма валидацию встроенной таблицы не проходит по
        // определению — решение уже принял гейт выше.
        let isKnownMCPTool = LiveMCPRuntime.shared.mcpDescriptor(
            forQualifiedName: WebToolProtocolEmulator.canonicalized(toolCall).name) != nil
        if !isKnownMCPTool,
           let validationError = WebToolProtocolEmulator.validate(toolCall, projectRoot: projectRoot,
                                                                  accessLevel: accessLevel) {
            return .deny(reason: WebToolProtocolEmulator.validationResultText(
                for: validationError, callName: call.name))
        }
        return .allow
    }

    /// - Input: одобренный вызов, состояние хода.
    /// - Output: результат для модели.
    /// - What: исполняет вызов (с вердиктом пользователя, если он был),
    ///   пишет его в журнал хода; картинку из read_file прикрепляет к
    ///   следующему сообщению, а модели отдаёт короткую пометку вместо
    ///   мегабайтов base64.
    /// - Dependencies: `WebToolExecutor`, `WebTurnActionLog`,
    ///   `ProjectWebToolExecutor.parseAttachedImage`.
    func engineExecute(_ call: WebEngineCall, loop: WebTurnLoopState) async -> String {
        let toolCall = WebToolCall(name: call.name, arguments: call.arguments)
        let userApproved = loop.approvedCalls.remove(IdleLoopDetector.signature(of: toolCall)) != nil
        let result = userApproved
            ? await executor.execute(toolCall, userApproved: true)
            : await executor.execute(toolCall)
        loop.actionLog.record(toolCall, result: result)
        if executor is ProjectWebToolExecutor,
           let image = ProjectWebToolExecutor.parseAttachedImage(from: result) {
            loop.pendingImages.append((image.mime, image.data))
            return "Image \"\(toolCall.arguments["path"] ?? "?")\" is attached to this message; analyze it visually."
        }
        return result
    }
}
