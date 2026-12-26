import SwiftUI
import AppKit

extension ChatPanelView {
// MARK: - Draft persistence

    /// - Input: chat whose draft is being restored.
    /// - Output: none; restores text and attachments only to that chat.
    /// - What: loads off the UI actor; pending edits take priority over the disk snapshot,
    ///   and a read failure never overwrites the composer with empty values.
    /// - Dependencies: `ChatDraftWriter`, `ChatDraftPayload`, the current session.
    package func loadDraft(for sessionID: String?) {
        parkQueuedEditIfLeaving(for: sessionID)
        assignDraftComposer(to: sessionID)
        guard let sessionID, !sessionID.isEmpty else { return }
        let writer = appState.environment.drafts
        refreshDraftWriteStatus(sessionID: sessionID)
        let startingText = messageText
        Task {
            let loaded = await Task.detached(priority: .utility) { writer.load(sessionID: sessionID) }.value
            guard messageStore.currentSessionID == sessionID, draftComposerSessionID == sessionID else { return }
            refreshDraftWriteStatus(sessionID: sessionID)
            guard messageText == startingText else { return }
            guard let snapshot = writer.snapshotToRestore(sessionID: sessionID, loaded: loaded) else { return }
            let decoded = ChatDraftPayload.decode(snapshot.attachmentsJSON)
            isRestoringDraft = true
            hydratedDraft = ChatDraftWriter.makeSnapshot(
                text: snapshot.text ?? "", images: decoded.images, files: decoded.files)
            messageText = snapshot.text ?? ""
            attachmentStore.replaceImages(decoded.images)
            attachmentStore.replaceFiles(decoded.files)
            isRestoringDraft = false
        }
    }

    /// - Input: the newly selected chat.
    /// - Output: none; detaches the previous chat's text and attachments from the visible editor.
    /// - What: a pending or failed read for a new chat must not leave the other chat's draft
    ///   in an editor that could submit it under the new chat ID.
    /// - Dependencies: the composers' draft owner, text and attachments.
    private func assignDraftComposer(to sessionID: String?) {
        guard draftComposerSessionID != sessionID else { return }
        isRestoringDraft = true
        draftComposerSessionID = sessionID
        hydratedDraft = ChatDraftWriter.Snapshot()
        messageText = ""
        attachmentStore.replaceImages([])
        attachmentStore.replaceFiles([])
        isRestoringDraft = false
    }

    /// - Input: none; reads the selected chat's draft failure status.
    /// - Output: one shared inline notice for centered and regular composers.
    /// - What: explicitly retries only SQLite, not the model request or the send flow.
    /// - Dependencies: `ChatDraftWriter.retryFailedWrite`, localized UI.
    @ViewBuilder package var draftSavingWarning: some View {
        if let sessionID = draftWriteFailedSessionID, messageStore.currentSessionID == sessionID {
            HStack {
                Label(L.t("Draft not saved. Copy important text before quitting."),
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.mimo.warning)
                Spacer(minLength: 8)
                Button(L.t("Retry draft save")) {
                    appState.environment.drafts.retryFailedWrite(
                        sessionID: sessionID, onStatusChange: { @MainActor @Sendable in
                            refreshDraftWriteStatus(sessionID: sessionID)
                        })
                }
            }
            .interfaceFont(size: 12)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityIdentifier("chatDraftSaveWarning")
        }
    }

    /// - Input: chat that started an operation.
    /// - Output: none; update the warning if this chat is still selected.
    /// - What: a completed background write may only change the visible notice for its own chat.
    /// - Dependencies: `ChatDraftWriter.hasFailedWrite`, the current session.
    private func refreshDraftWriteStatus(sessionID: String) {
        guard messageStore.currentSessionID == sessionID else { return }
        draftWriteFailedSessionID = appState.environment.drafts.hasFailedWrite(sessionID: sessionID) ? sessionID : nil
    }

    /// - Input: чат, который сейчас открывается (nil — ни один).
    /// - Output: нет.
    /// - What: если в композере правится сообщение из очереди другого чата,
    ///   возвращает его в очередь того чата, а отложенный черновик того чата
    ///   записывает обратно как его черновик. Раньше смена чата теряла
    ///   правку, а черновик первого чата появлялся во втором после отправки
    ///   (аудит 2026-12-11, F34).
    /// - Dependencies: `messageQueue`, `ChatDraftWriter`, состояние композера.
    package func parkQueuedEditIfLeaving(for newSessionID: String?) {
        guard let editSession = queuedEditSessionID, editSession != newSessionID else { return }
        if composerHoldsQueuedMessage {
            let editing = ComposerDraftSnapshot(
                text: messageText,
                files: attachmentStore.attachedFiles,
                images: attachmentStore.attachedImages)
            if !editing.isEmpty {
                messageQueue.enqueue(
                    text: editing.text,
                    files: editing.files,
                    images: editing.images,
                    type: MessageType(from: appState.agentMode),
                    sessionID: editSession)
            }
        }
        let draft = stashedComposerDraft
        appState.environment.drafts.save(
            sessionID: editSession,
            text: draft?.text ?? "",
            images: draft?.images ?? [],
            files: draft?.files ?? [],
            onStatusChange: { @MainActor @Sendable in refreshDraftWriteStatus(sessionID: editSession) })
        stashedComposerDraft = nil
        restoreStashedDraftAfterSend = false
        composerHoldsQueuedMessage = false
        queuedEditSessionID = nil
    }

    /// - Input: нет — читает `messageText`, вложения и текущую сессию.
    /// - Output: нет — изменившийся снапшот уходит в `ChatDraftWriter`.
    /// - What: вызывается на каждое изменение текста и каждое изменение
    ///   вложений, без дебаунса. Восстановление снимка не является новым вводом.
    /// - Dependencies: `ChatDraftWriter`, `isRestoringDraft`.
    package func saveDraftImmediately() {
        guard !isRestoringDraft,
              let sessionID = messageStore.currentSessionID, !sessionID.isEmpty,
              draftComposerSessionID == sessionID else { return }
        let snapshot = ChatDraftWriter.makeSnapshot(
            text: messageText, images: attachmentStore.attachedImages, files: attachmentStore.attachedFiles)
        if hydratedDraft == snapshot { return }
        hydratedDraft = nil
        appState.environment.drafts.save(
            sessionID: sessionID, snapshot: snapshot,
            onStatusChange: { @MainActor @Sendable in refreshDraftWriteStatus(sessionID: sessionID) })
    }

    /// - Input: уведомление `composerInputRequested` от API-действия
    ///   `composer.input` (userInfo: sessionId/text/mode/images/files).
    /// - Output: нет — текст и вложения применяются к живому композеру.
    /// - What: GUI-автоматизация средствами встроенного API (без
    ///   Accessibility): текст пишется в тот же `@State`, что и ручной ввод,
    ///   картинки/файлы идут через `importResult` стора — дальше срабатывает
    ///   обычный немедленный путь сохранения черновика в БД.
    /// - Dependencies: `messageText`, `MessageAttachmentStore`, `ChatDraftWriter`.
    package func handleComposerInput(_ notification: Notification) {
        let info = notification.userInfo ?? [:]
        MyCoderAPIServer.appendLog(
            "composer.input received session=\(info["sessionId"] as? String ?? "nil") current=\(messageStore.currentSessionID ?? "nil") textLen=\((info["text"] as? String)?.count ?? 0)")
        if let sessionID = info["sessionId"] as? String, !sessionID.isEmpty,
           sessionID != messageStore.currentSessionID { return }
        assignDraftComposer(to: messageStore.currentSessionID)
        if let text = info["text"] as? String {
            if (info["mode"] as? String) == "replace" {
                messageText = text
            } else {
                messageText += text
            }
        }
        var result = ClipboardPasteResult()
        if let rawImages = info["images"] as? [[String: Any]] {
            result.images = rawImages.compactMap { item -> ClipboardImage? in
                guard let base64 = item["base64"] as? String, !base64.isEmpty else { return nil }
                return ClipboardImage(
                    base64: base64,
                    mimeType: item["mimeType"] as? String ?? "image/png")
            }
        }
        if let rawFiles = info["files"] as? [[String: Any]] {
            result.files = rawFiles.compactMap { item -> FileInfo? in
                guard let name = item["name"] as? String, !name.isEmpty else { return nil }
                let type = FileType(rawValue: item["type"] as? String ?? "") ?? .unknown
                return FileInfo(name: name, type: type, path: item["path"] as? String)
            }
        }
        if !result.isEmpty {
            attachmentStore.importResult(result, showErrorOnEmpty: false)
        }
        // Явное сохранение: в centered-ветке (пустой чат) onChange текста
        // может отсутствовать в иерархии — путь черновика не должен от
        // неё зависеть. Дедуп writer'а режет двойные записи.
        saveDraftImmediately()
        appState.inputFocusRequest += 1
    }

    /// - Input: нет.
    /// - Output: нет — подписка на `composerInputRequested` стоит.
    /// - What: ставится из onAppear вместо модификатора в гигантской
    ///   цепочке body (ещё один .onReceive переполнял type-check View).
    /// - Dependencies: `handleComposerInput`, NotificationCenter.
    package func installComposerInputObserver() {
        guard composerInputObserverToken == nil else { return }
        composerInputObserverToken = NotificationCenter.default.addObserver(
            forName: .composerInputRequested, object: appState.environment, queue: .main
        ) { notification in
            handleComposerInput(notification)
        }
    }

    /// - Input: нет.
    /// - Output: нет — подписка снята.
    /// - What: пара к `installComposerInputObserver` для onDisappear.
    /// - Dependencies: NotificationCenter.
    package func removeComposerInputObserver() {
        if let composerInputObserverToken {
            NotificationCenter.default.removeObserver(composerInputObserverToken)
            self.composerInputObserverToken = nil
        }
    }

    /// - Input: нет — текущая сессия.
    /// - Output: нет — черновик сессии очищается (текст и вложения).
    /// - What: вызывается после отправки; писатель ставит очистку в ту же
    ///   последовательную очередь, порядок относительно прошлых сохранений
    ///   сохраняется.
    /// - Dependencies: `ChatDraftWriter.clear`.
    package func clearDraft() {
        guard let sessionID = messageStore.currentSessionID, !sessionID.isEmpty else { return }
        hydratedDraft = nil
        appState.environment.drafts.clear(
            sessionID: sessionID,
            onStatusChange: { @MainActor @Sendable in refreshDraftWriteStatus(sessionID: sessionID) })
    }
}
