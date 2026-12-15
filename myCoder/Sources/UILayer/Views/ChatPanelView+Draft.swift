import SwiftUI
import AppKit

extension ChatPanelView {
// MARK: - Draft persistence

    /// - Input: `sessionID` — чат, чей черновик восстанавливается.
    /// - Output: нет — текст и вложения ставятся в композер, если сессия ещё
    ///   актуальна к моменту чтения из БД.
    /// - What: читает черновик (`ChatDraftWriter.load`) в фоне, затем на
    ///   главном потоке восстанавливает текст и вложения одним проходом;
    ///   `isRestoringDraft` глушит хук вложений, а кэш writer'а праймится
    ///   восстановленным снапшотом, чтобы onChange не переписал то же самое.
    /// - Dependencies: `ChatDraftWriter`, `ChatDraftPayload`, `MessageAttachmentStore`.
    package func loadDraft(for sessionID: String?) {
        parkQueuedEditIfLeaving(for: sessionID)
        guard let sessionID = sessionID, !sessionID.isEmpty else {
            messageText = ""
            return
        }
        Task {
            let persisted = ChatDraftWriter.shared.load(sessionID: sessionID)
            await MainActor.run {
                guard messageStore.currentSessionID == sessionID else { return }
                let decoded = ChatDraftPayload.decode(persisted.attachmentsJSON)
                isRestoringDraft = true
                messageText = persisted.text ?? ""
                attachmentStore.replaceImages(decoded.images)
                attachmentStore.replaceFiles(decoded.files)
                ChatDraftWriter.shared.prime(
                    sessionID: sessionID,
                    snapshot: ChatDraftWriter.Snapshot(
                        text: persisted.text,
                        attachmentsJSON: persisted.attachmentsJSON))
                isRestoringDraft = false
            }
        }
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
        ChatDraftWriter.shared.save(
            sessionID: editSession,
            text: draft?.text ?? "",
            images: draft?.images ?? [],
            files: draft?.files ?? [])
        stashedComposerDraft = nil
        restoreStashedDraftAfterSend = false
        composerHoldsQueuedMessage = false
        queuedEditSessionID = nil
    }

    /// - Input: нет — читает `messageText`, вложения и текущую сессию.
    /// - Output: нет — изменившийся снапшот уходит в `ChatDraftWriter`.
    /// - What: вызывается на каждое изменение текста и каждое изменение
    ///   вложений (хук стора), без дебаунса: написанное должно пережить
    ///   даже жёсткое завершение приложения.
    /// - Dependencies: `ChatDraftWriter`, `isRestoringDraft`.
    package func saveDraftImmediately() {
        guard !isRestoringDraft,
              let sessionID = messageStore.currentSessionID, !sessionID.isEmpty else { return }
        ChatDraftWriter.shared.save(
            sessionID: sessionID,
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles)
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
            forName: .composerInputRequested, object: nil, queue: .main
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
        ChatDraftWriter.shared.clear(sessionID: sessionID)
    }
}
