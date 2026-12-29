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
    package func runPerRoleTurn(_ input: RoutedToolTurnInput, turn: TurnPhaseCenter.Turn) async {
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
        guard isSettledOrdinaryPredecessorCurrent(input.ordinaryPredecessorScope, sessionID: input.sendSessionID) else {
            failUnsettledOrdinaryDispatch(turn)
            return
        }
        let resolver = ModelRouteResolver(configuration: snapshot.configuration, primary: snapshot.primary)
        let executionKind = resolver.assignment(for: .execution)
            .map { RoleTransportResolver.kind(for: $0, context: snapshot.context) } ?? .unresolved
        let reason = RoutedToolTurnLogic.textOnlyReason(agentMode: input.agentMode, executionKind: executionKind)
        guard RoutedToolTurnLogic.toolsEnabled(snapshot.configuration), reason == nil else {
            await runRoutedTurn(
                assistantID: input.assistantID,
                sendSessionID: input.sendSessionID,
                turn: turn,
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
                                   presenter: ChatRoutedTurnPresenter(view: self, turn: turn),
                                   console: appState.environment.console,
                                   toolServices: appState.environment.toolServices).run()
    }
}

/// Показ хода маршрута в чате (книга, п. 3.1).
@MainActor
package final class ChatRoutedTurnPresenter: RoutedTurnPresenter {
    let view: ChatPanelView
    private var turn: TurnPhaseCenter.Turn

    init(view: ChatPanelView, turn: TurnPhaseCenter.Turn) {
        self.view = view
        self.turn = turn
    }

    /// - Input: роль, модель, id ответа (nil — не трогать текст ответа).
    /// - Output: нет.
    /// - What: строка «⚙️ роль → провайдер/модель…» в пузыре, пока роль
    ///   думает; ревью не затирает уже готовый ответ исполнителя.
    /// - Dependencies: `TurnPhaseCenter`, `MessageStore.updateLiveAssistantReply`, `GenerationLogStore`.
    package func showRouteProgress(role: ModelRole, assignment: ModelAssignment, messageID: String?) {
        let progressTurn = turn
        let phases = view.appState.environment.turnPhases
        guard messageID == nil || messageID == progressTurn.assistantID,
              phases.move(to: .requesting, for: progressTurn) else { return }
        let model = "\(assignment.providerID)/\(assignment.modelID)"
        if let sessionID = progressTurn.sessionID {
            view.appState.environment.console.store.log(
                sessionID: sessionID, "role \(role.displayName) → \(model)")
        }
        let line = "⚙️ \(role.displayName) → \(model)…"
        if messageID != nil {
            let applied = view.messageStore.updateLiveAssistantReply(for: progressTurn, phases: phases) {
                $0.content = line
            }
            guard applied else { return }
        }
        // Review does not replace the answer. Only the same panel attempt
        // can change the label/busy status after synchronous observation.
        guard view.currentAssistantTurn == progressTurn, phases.isActive(progressTurn) else { return }
        if messageID != nil { view.streamingText = line }
        view.appState.isLoading = true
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
        guard view.appState.environment.turnPhases.isActive(turn), !Task.isCancelled else {
            return turn.assistantID ?? ""
        }
        let id = UUID().uuidString
        turn = view.appState.beginGeneration(sessionID: sessionID, assistantID: id, continuing: turn)
        view.currentAssistantTurn = turn
        view.messageStore.append(Message(id: id, role: .assistant, content: "", isStreaming: true), to: sessionID)
        view.currentAssistantMessageID = id
        view.appState.isLoading = true
        view.streamingText = ""
        return id
    }

    /// - Input: id ответа. - Output: нет.
    /// - What: писатель без цикла инструментов — честная заметка в ответе.
    /// - Dependencies: `RoutedToolTurnLogic.textOnlyNote`, `MessageStore.updateLiveAssistantReply`.
    package func markWriterTextOnly(messageID: String) {
        let writerTurn = turn
        guard messageID == writerTurn.assistantID else { return }
        _ = view.messageStore.updateLiveAssistantReply(for: writerTurn, phases: view.appState.environment.turnPhases) {
            $0.content = L.t(RoutedToolTurnLogic.textOnlyNote)
            $0.isFinished = true
            $0.setStreaming(false)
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
            assistantID: messageID, sendSessionID: input.sendSessionID, turn: turn, finishesTurn: false,
            modelText: text, files: input.files, images: input.images,
            preparation: input.preparation, instruction: input.instruction,
            agentMode: input.agentMode, isProjectlessTurn: input.isProjectlessTurn,
            historyAdmission: .routed, ordinaryPredecessorScope: input.ordinaryPredecessorScope)
        return view.messageStore.message(id: messageID)?.content ?? ""
    }

    /// Closes the turn: journal, route chips, final text where no writer
    /// answered, chat state back to idle.
    ///
    /// - Input: ход, id последнего ответа, журнал, текст итога (nil —
    ///   оставить ответ исполнителя), был ли исполнитель.
    /// - Output: нет.
    /// - What: журнал пишется всегда, в том числе при ошибке и остановке.
    /// - Dependencies: `AppState.recordRouteJournalEntry`, `MessageStore.deliverRoutedToolReply`.
    package func finish(_: RoutedToolTurnInput, messageID: String, entries: [TurnRouteJournalEntry],
                        text: String?, writerAnswered: Bool) {
        let settledTurn = turn
        if let sid = settledTurn.sessionID {
            view.appState.environment.console.store.log(
                sessionID: sid, "routed tool turn finish entries=\(entries.count) text=\(text?.count ?? 0) chars")
        }
        for entry in entries { view.appState.recordRouteJournalEntry(entry) }
        let terminal: TurnPhase
        if Task.isCancelled {
            terminal = .cancelled
        } else if let error = entries.last?.error {
            terminal = .failed(reason: error)
        } else {
            terminal = .finished
        }
        // The journal can outlive the attempt, but the reply and panel cannot.
        let phases = view.appState.environment.turnPhases
        guard settledTurn.assistantID == messageID else { return }
        view.messageStore.deliverRoutedToolReply(
            for: settledTurn, messageID: messageID, phases: phases, entries: entries,
            text: text, writerAnswered: writerAnswered,
            finish: { view.appState.endGeneration($0, phase: terminal) })
        guard view.currentAssistantTurn == settledTurn,
              phases.turn(for: settledTurn.sessionID) == settledTurn, !phases.isActive(settledTurn) else { return }
        if case .finished = terminal, writerAnswered { view.recordCompletion(settledTurn) }
        view.streamingText = ""
        view.currentAssistantMessageID = nil
        view.currentAssistantTurn = nil
        view.appState.isLoading = false
    }

    /// - Input: чат. - Output: рабочая папка инструментов.
    /// - What: корень проекта для читающих ролей.
    /// - Dependencies: `AppState.toolWorkingDirectory`.
    package func toolWorkingDirectory(sessionID: String?) -> String {
        view.appState.toolWorkingDirectory(forSession: sessionID)
    }
}
