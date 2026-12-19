import Foundation

import MyCoderCore
import MyCoderServices

/// Router turn WITH tools (owner 2026-12-13): the context is assembled once by
/// the send pipeline (system prompt, point context, history) and handed down
/// the chain. Граф ролей и запросы ролей — в `RoutedToolTurnRunner`
/// (книга, п. 3.1); вью показывает прогресс, заметки и итог.
extension ChatPanelView {

    /// Runs one per-role send. Chooses the tool turn or the old text-only
    /// chain (with a visible note when the executor cannot use tools).
    ///
    /// Вход: собранный ход (`RoutedToolTurnInput`).
    /// Выход: нет (сообщения, журнал маршрута и состояние чата обновлены).
    /// Что: один раз решает путь, затем роли идут по графу.
    /// Зависимости: `RoutedToolTurnLogic`, `runRoutedTurn`, `buildRoutedTurnSnapshot`,
    /// `RoutedToolTurnRunner`.
    package func runPerRoleTurn(_ input: RoutedToolTurnInput) async {
        if let sid = input.sendSessionID ?? messageStore.currentSessionID {
            appState.environment.console.store.log(
                sessionID: sid, "routed turn start (per-role tools)")
        }
        let snapshot = await MainActor.run {
            buildRoutedTurnSnapshot(
                sessionID: input.sendSessionID,
                request: input.request,
                agentMode: input.agentMode,
                files: input.files,
                images: input.images
            )
        }
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        let executionKind = resolver.assignment(for: .execution)
            .map { RoleTransportResolver.kind(for: $0, context: snapshot.context) } ?? .unresolved
        let reason = RoutedToolTurnLogic.textOnlyReason(agentMode: input.agentMode, executionKind: executionKind)
        guard RoutedToolTurnLogic.toolsEnabled(snapshot.configuration), reason == nil else {
            await runRoutedTurn(
                assistantID: input.assistantID,
                sendSessionID: input.sendSessionID,
                request: input.request,
                files: input.files,
                images: input.images,
                agentMode: input.agentMode
            )
            if let reason, RoutedToolTurnLogic.toolsEnabled(snapshot.configuration) {
                await MainActor.run {
                    messageStore.append(TurnNoticeBuilder.warningNotice(L.t(reason)), to: input.sendSessionID)
                }
            }
            return
        }
        await RoutedToolTurnRunner(input: input, snapshot: snapshot,
                                   presenter: ChatRoutedTurnPresenter(view: self),
                                   console: appState.environment.console).run()
    }
}

/// Показ хода маршрута в чате (книга, п. 3.1).
@MainActor
package struct ChatRoutedTurnPresenter: RoutedTurnPresenter {
    let view: ChatPanelView

    /// - Input: роль, модель, id ответа (nil — не трогать текст ответа).
    /// - Output: нет.
    /// - What: строка «⚙️ роль → провайдер/модель…» в пузыре, пока роль
    ///   думает; ревью не затирает уже готовый ответ исполнителя.
    /// - Dependencies: `messageStore`, `streamingText`, `GenerationLogStore`.
    package func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {
        let sessionID = messageID.flatMap { view.messageStore.sessionID(owningMessageID: $0) }
            ?? view.messageStore.currentSessionID
        if let sessionID {
            view.appState.environment.console.store.log(
                sessionID: sessionID, "role \(role.displayName) → \(assignment.providerID)/\(assignment.modelID)")
        }
        view.appState.isLoading = true
        view.appState.beginGeneration(sessionID: sessionID)
        let line = "⚙️ \(role.displayName) → \(assignment.providerID)/\(assignment.modelID)…"
        guard let messageID else { return }
        view.streamingText = line
        view.messageStore.update(id: messageID) { $0.content = line }
    }

    /// - Input: текст, id чата. - Output: нет.
    /// - What: системная строка в ленте (не входит в историю модели).
    /// - Dependencies: `TurnNoticeBuilder`, `messageStore`.
    package func appendRouteNotice(_ text: String, sessionID: String?) {
        view.messageStore.append(TurnNoticeBuilder.warningNotice(text), to: sessionID)
    }

    /// - Input: id чата. - Output: id нового сообщения ассистента.
    /// - What: новый пузырь для ответа исправления, ход снова «идёт».
    /// - Dependencies: `messageStore`, `appState`, `currentAssistantMessageID`.
    package func startCorrectionMessage(sessionID: String?) -> String {
        let id = UUID().uuidString
        view.messageStore.append(Message(id: id, role: .assistant, content: "", isStreaming: true), to: sessionID)
        view.currentAssistantMessageID = id
        view.appState.isLoading = true
        view.appState.beginGeneration(sessionID: sessionID)
        view.streamingText = ""
        return id
    }

    /// - Input: id ответа. - Output: нет.
    /// - What: писатель без цикла инструментов — честная заметка в ответе.
    /// - Dependencies: `RoutedToolTurnLogic.textOnlyNote`.
    package func markWriterTextOnly(messageID: String) {
        view.messageStore.update(id: messageID) { msg in
            msg.content = L.t(RoutedToolTurnLogic.textOnlyNote)
            msg.isFinished = true
            msg.setStreaming(false)
        }
    }

    /// - Input: модель писателя, текст, id ответа и ход.
    /// - Output: текст ответа после хода.
    /// - What: обычный ход чата с инструментами в этом ответе.
    /// - Dependencies: `runOpenAICompatibleDirectTurn`.
    package func runWriter(target: RoutedToolTurnLogic.WriterTarget, text: String, messageID: String,
                           input: RoutedToolTurnInput) async -> String {
        await view.runOpenAICompatibleDirectTurn(
            primary: RotationTarget(providerID: target.providerID, baseURL: target.baseURL,
                                    apiKey: target.apiKey, model: target.model),
            assistantID: messageID, sendSessionID: input.sendSessionID,
            modelText: text, files: input.files, images: input.images,
            preparation: input.preparation, instruction: input.instruction,
            agentMode: input.agentMode, isProjectlessTurn: input.isProjectlessTurn)
        return view.messageStore.message(id: messageID)?.content ?? ""
    }

    /// Closes the turn: journal, route chips, final text where no writer
    /// answered, chat state back to idle.
    ///
    /// - Input: ход, id последнего ответа, журнал, текст итога (nil —
    ///   оставить ответ исполнителя), был ли исполнитель.
    /// - Output: нет.
    /// - What: журнал пишется всегда, в том числе при ошибке и остановке.
    /// - Dependencies: `AppState.recordRouteJournalEntry`, `RoutedTurnLogic.chips`.
    package func finish(_ input: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                        text: String?, writerAnswered: Bool) {
        if let sid = input.sendSessionID ?? view.messageStore.currentSessionID {
            view.appState.environment.console.store.log(
                sessionID: sid, "routed tool turn finish entries=\(entries.count) text=\(text?.count ?? 0) chars")
        }
        for entry in entries { view.appState.recordRouteJournalEntry(entry) }
        let chips = RoutedTurnLogic.chips(entries: entries)
        view.messageStore.update(id: messageID) { msg in
            if let text, !writerAnswered {
                msg.content = ToolProtocolStripping.visibleText(from: text)
            }
            msg.parts.removeAll { if case .routeInfo = $0 { return true } else { return false } }
            if !chips.isEmpty { msg.parts.append(.routeInfo(chips: chips)) }
            msg.isFinished = true
            msg.setStreaming(false)
        }
        view.appState.isLoading = false
        view.appState.endGeneration(sessionID: input.sendSessionID)
        view.streamingText = ""
        view.currentAssistantMessageID = nil
    }

    /// - Input: чат. - Output: рабочая папка инструментов.
    /// - What: корень проекта для читающих ролей.
    /// - Dependencies: `AppState.toolWorkingDirectory`.
    package func toolWorkingDirectory(sessionID: String?) -> String {
        view.appState.toolWorkingDirectory(forSession: sessionID)
    }
}
