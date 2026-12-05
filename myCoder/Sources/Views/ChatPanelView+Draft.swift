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
    func loadDraft(for sessionID: String?) {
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

    /// - Input: нет — читает `messageText`, вложения и текущую сессию.
    /// - Output: нет — изменившийся снапшот уходит в `ChatDraftWriter`.
    /// - What: вызывается на каждое изменение текста и каждое изменение
    ///   вложений (хук стора), без дебаунса: написанное должно пережить
    ///   даже жёсткое завершение приложения.
    /// - Dependencies: `ChatDraftWriter`, `isRestoringDraft`.
    func saveDraftImmediately() {
        guard !isRestoringDraft,
              let sessionID = messageStore.currentSessionID, !sessionID.isEmpty else { return }
        ChatDraftWriter.shared.save(
            sessionID: sessionID,
            text: messageText,
            images: attachmentStore.attachedImages,
            files: attachmentStore.attachedFiles)
    }

    /// - Input: нет — текущая сессия.
    /// - Output: нет — черновик сессии очищается (текст и вложения).
    /// - What: вызывается после отправки; писатель ставит очистку в ту же
    ///   последовательную очередь, порядок относительно прошлых сохранений
    ///   сохраняется.
    /// - Dependencies: `ChatDraftWriter.clear`.
    func clearDraft() {
        guard let sessionID = messageStore.currentSessionID, !sessionID.isEmpty else { return }
        ChatDraftWriter.shared.clear(sessionID: sessionID)
    }
}
