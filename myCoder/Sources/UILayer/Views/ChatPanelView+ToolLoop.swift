import Foundation

import MyCoderServices
import AppKit

/// Декомпозиция `ChatPanelView` (audit B3): tool-loop-хелперы прямых
/// OpenAI-совместимых провайдеров вынесены из God-файла целиком, без
/// изменения тел. Никакого изменения поведения — только переезд в
/// отдельный extension-файл, чтобы `ChatPanelView.swift` уменьшался.
extension ChatPanelView {

    /// Регистрирует все ожидающие approvals одного сообщения в центре
    /// approvals и показывает уведомления.
    ///
    /// Вход: approvals, id assistant-сообщения. Выход: нет.
    /// Зависимости: `ToolApprovalCenter`, `appState`, `messageStore`.
    @MainActor
    /// - Input: `approvals` — [PendingToolApproval], `assistantID` — String
    /// - Output: нет
    /// - What: Регистрирует все ожидающие approvals одного сообщения в центре approvals и показывает уведомления.
    /// - Dependencies: `PendingToolApproval`, `ToolApprovalCenter.shared`, `AppNotification`, `Tool`, `Allow`, `MyCoderAPIServer.appendLog`
    package func enqueueLocalToolApprovals(
        _ approvals: [PendingToolApproval],
        assistantID: String,
        sessionID capturedSessionID: String? = nil,
        turn: TurnPhaseCenter.Turn? = nil
    ) {
        guard !approvals.isEmpty else { return }
        if let turn {
            guard turn.assistantID?.utf8.elementsEqual(assistantID.utf8) == true,
                  let capturedSessionID, turn.sessionID?.utf8.elementsEqual(capturedSessionID.utf8) == true else { return }
            let presented = messageStore.updateLiveAssistantReply(for: turn, phases: appState.environment.turnPhases) { msg in
                let existing = Set(msg.pendingApprovals.map(\.id))
                msg.pendingApprovals.append(contentsOf: approvals.filter { !existing.contains($0.id) })
                msg.setStreaming(true)
            }
            guard presented else {
                // An absent/stale card cannot leave the ordinary executor
                // awaiting an unregistered approval forever. Refuse it.
                let center = appState.environment.approvals
                for approval in approvals {
                    center.register(approval, sessionID: capturedSessionID, assistantID: assistantID)
                    center.resolve(id: approval.id, approved: false)
                }
                return
            }
        } else if messageStore.message(id: assistantID)?.isFinished == true { return }
        let sessionID = capturedSessionID
            ?? messageStore.sessionID(owningMessageID: assistantID)
            ?? messageStore.currentSessionID
            ?? appState.selectedSession?.id
            ?? ""
        let sessionTitle = appState.sessions.first(where: { $0.id == sessionID })?.title
            ?? appState.selectedSession?.title
            ?? "myCoder"
        var needsUserAttention = false
        for approval in approvals {
            appState.environment.approvals.register(
                approval,
                sessionID: sessionID,
                assistantID: assistantID
            )
            // Оркестратор решает сам (owner directive 2026-12-06): карточка
            // мигнёт до вердикта, но уведомление/звук пользователю не нужны.
            // Деструктивные здесь не оказываются (гейт в хелпере).
            if orchestratorShouldAutoApprove(approval) {
                scheduleOrchestratorApproval(approval, sessionID: sessionID)
                continue
            }
            needsUserAttention = true
            appState.notificationService.add(AppNotification(
                id: approval.id,
                title: "Tool approval needed",
                message: "\(approval.tool) is waiting in \(sessionTitle). Allow or deny it in the chat.",
                type: .info,
                action: sessionID.isEmpty
                    ? nil
                    : .openMessage(sessionID: sessionID, messageID: assistantID)
            ))
        }
        if turn == nil {
            messageStore.update(id: assistantID) { msg in
                let existing = Set(msg.pendingApprovals.map(\.id))
                msg.pendingApprovals.append(contentsOf: approvals.filter { !existing.contains($0.id) })
                msg.setStreaming(true)
            }
        }
        MyCoderAPIServer.appendLog(
            "⏸ queued local tool approvals: " + approvals.map { "\($0.tool) id=\($0.id)" }.joined(separator: ", ")
        )
        let consoleSession = turn?.sessionID ?? messageStore.sessionID(owningMessageID: assistantID)
        let names = approvals.map(\.tool).joined(separator: ", ")
        Task { await appState.environment.console.record(consoleSession, "⏸ approval requested: \(names)") }
        if let consoleSession {
            appState.environment.console.store.setStatus(sessionID: consoleSession, "⏸ " + L.t("Waiting for your approval: %@", names))
        }
        if needsUserAttention { playLocalApprovalSound() }
    }

    /// Показывает интерактивный вопрос: карточка над композером, простое
    /// (не warning/error) уведомление и короткий звук «вопрошания».
    ///
    /// Вход: ожидающий вопрос или nil (скрыть).
    /// Выход: нет.
    /// Зависимости: `appState`, `QuestionSoundPlayer`, `AppNotification`.
    @MainActor
    /// - Input: `pending` — PendingQuestionRequest?
    /// - Output: нет
    /// - What: Показывает интерактивный вопрос: карточка над композером, простое (не warning/error) уведомление и короткий звук «вопрошания».
    /// - Dependencies: `PendingQuestionRequest`, `QuestionSoundPlayer.play`, `AppNotification`, `AppLocalizationKey.locInteractiveQuestion`
    package func presentLocalQuestion(_ pending: PendingQuestionRequest?, sessionID capturedSessionID: String? = nil) {
        if let pending {
            let sessionID = capturedSessionID ?? messageStore.currentSessionID
                ?? appState.selectedSession?.id
                ?? ""
            let bound = pending.withSessionID(sessionID)
            appState.pendingQuestionRequest = bound
            QuestionSoundPlayer.play(sessionID: sessionID)
            let prompt = bound.questions.first?.prompt ?? ""
            appState.notificationService.add(AppNotification(
                id: pending.requestID,
                title: L.t(AppLocalizationKey.locInteractiveQuestion),
                message: prompt,
                type: .info,
                action: sessionID.isEmpty ? nil : .openSession(sessionID)
            ))
        } else {
            appState.pendingQuestionRequest = nil
        }
    }

    /// Ждёт вердикт пользователя по одному approval.
    ///
    /// Вход: approval, id assistant-сообщения. Выход: Bool (approved).
    /// Зависимости: `ToolApprovalCenter`, `messageStore`, `appState`.
    @MainActor
    /// - Input: `approval` — PendingToolApproval, `assistantID` — String
    /// - Output: Bool
    /// - What: Ждёт вердикт пользователя по одному approval.
    /// - Dependencies: `PendingToolApproval`, `ToolApprovalCenter.shared`, `MyCoderAPIServer.appendLog`, `AppEnvironment.console`, `ChatConsole.record`
    package func awaitLocalToolApproval(
        _ approval: PendingToolApproval,
        assistantID: String,
        turn: TurnPhaseCenter.Turn? = nil
    ) async -> Bool {
        let approved = await appState.environment.approvals.awaitVerdict(id: approval.id)
        appState.notificationService.remove(approval.id)
        guard !Task.isCancelled, turn.map(appState.environment.turnPhases.isActive) != false else { return false }
        if let turn {
            _ = messageStore.updateLiveAssistantReply(for: turn, phases: appState.environment.turnPhases) { msg in
                msg.pendingApprovals.removeAll { $0.id == approval.id }
            }
        } else {
            messageStore.update(id: assistantID) { msg in
                msg.pendingApprovals.removeAll { $0.id == approval.id }
            }
        }
        MyCoderAPIServer.appendLog(
            "⏸ local tool approval resolved: \(approval.tool) approved=\(approved) id=\(approval.id)"
        )
        let consoleSession = turn?.sessionID ?? messageStore.sessionID(owningMessageID: assistantID)
        if let consoleSession { appState.environment.console.store.setStatus(sessionID: consoleSession, nil) }
        Task { await appState.environment.console.record(consoleSession, "⏵ approval \(approved ? "granted" : "denied"): \(approval.tool)") }
        return approved
    }

    /// Переприкрепляет ожидающие approvals после переключения чата.
    ///
    /// Вход: id сессии. Выход: нет.
    /// Зависимости: `ToolApprovalCenter`, `messageStore`.
    @MainActor
    /// - Input: `sessionID` — String
    /// - Output: нет
    /// - What: Переприкрепляет ожидающие approvals после переключения чата.
    /// - Dependencies: `ToolApprovalCenter.shared`
    package func reattachPendingApprovals(sessionID: String) {
        let assistantIDs = Set(
            messageStore.messages
                .filter { $0.role == .assistant }
                .map(\.id)
        )
        let grouped = appState.environment.approvals.pendingApprovals(matchingAssistantIDs: assistantIDs)
        guard !grouped.isEmpty else { return }
        messageStore.setPendingApprovals(grouped)
    }

    /// Публикует таймлайн прямого хода без итогового ответа.
    ///
    /// Вход: таймлайн хода, id assistant-сообщения. Выход: нет.
    /// Что: сокращение для частого `publishToolParts(directTimelineParts(…, answer: ""))`.
    /// Зависимости: `AssistantTurnPartsLogic`, `publishToolParts`.
    @MainActor
    package func publishTimeline(_ timeline: [MessagePartContent], assistantID: String,
                                 turn: TurnPhaseCenter.Turn? = nil) {
        publishToolParts(
            AssistantTurnPartsLogic.directTimelineParts(timeline: timeline, answer: ""),
            assistantID: assistantID, turn: turn
        )
    }

    /// Слить замену частей с сохранением служебных заметок хода.
    ///
    /// - Input: `existing` — текущие части сообщения; `replacement` — новые.
    /// - Output: части со спойлером сборки контекста первым и retry-заметкой
    ///   перед финальным текстом.
    /// - What: единый шов для всех публикаций таймлайна (стрим/финал/тулы),
    ///   чтобы перезапись `parts` не сносила видимые в чате события.
    /// - Dependencies: `MessageResponseMergeLogic.mergedDisplayParts`.
    package func mergedDisplayParts(
        existing: [MessagePartContent],
        into replacement: [MessagePartContent]
    ) -> [MessagePartContent] {
        MessageResponseMergeLogic.mergedDisplayParts(existing: existing, into: replacement)
    }

    /// Публикует таймлайн-части в сообщение чата (стриминг).
    ///
    /// Вход: части, id assistant-сообщения, опциональный контент.
    /// Выход: нет. Зависимости: `messageStore`.
    @MainActor
    /// - Input: `parts` — [MessagePartContent], `assistantID` — String, `content` — String?
    /// - Output: нет
    /// - What: Публикует таймлайн-части в сообщение чата (стриминг).
    /// - Dependencies: `MessagePartContent`
    package func publishToolParts(
        _ parts: [MessagePartContent],
        assistantID: String,
        content: String? = nil,
        turn: TurnPhaseCenter.Turn? = nil
    ) {
        let fill: (inout Message) -> Void = { msg in
            msg.parts = self.mergedDisplayParts(existing: msg.parts, into: parts)
            if let content { msg.content = content }
            msg.setStreaming(true)
        }
        if let turn {
            guard turn.assistantID?.utf8.elementsEqual(assistantID.utf8) == true else { return }
            _ = messageStore.updateLiveAssistantReply(for: turn, phases: appState.environment.turnPhases, fill: fill)
        } else { messageStore.update(id: assistantID, mutate: fill) }
    }

    /// Проигрывает звук для ожидающего approval.
    ///
    /// Вход: нет. Выход: нет. Зависимости: `NSSound`.
    /// - Input: нет
    /// - Output: нет
    /// - What: Проигрывает звук для ожидающего approval.
    /// - Dependencies: `ChatSound.approval`
    package func playLocalApprovalSound() {
        ChatSound.approval.play()
    }
}
