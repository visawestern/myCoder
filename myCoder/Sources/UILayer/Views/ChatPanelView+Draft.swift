import SwiftUI
import AppKit
import MyCoderStorage

/// One pending asynchronous read, not permission to edit or send.
struct DraftHydrationReceipt: Equatable {
    let id = UUID()
    let sessionBytes: Data
    let backendVisit: WorkspaceSceneBackendVisit
    let feedVisit: UUID
    let bridgeIdentity: ObjectIdentifier
    let storage: LocalCommandStorageStamp?
}

extension ChatPanelView {
// MARK: - Draft persistence

    /// - Input: original API claim's chat, provenance and optional newly created chat ID.
    /// - Output: whether the fresh or returning-empty editor path may mark its accepted launch.
    /// - What: bind only a fresh claim or a cached known-empty destination before sending; retire previous hydration.
    /// - Dependencies: ChatDraftWriter.Snapshot, live composer state and assignDraftComposer.
    @MainActor func prepareAPIEditorForSend(chatId: String?, origin: ComposerSendProvenance,
                                            createdChatID: String?) -> Bool {
        let fresh = origin == .apiHuman && createdChatID != nil && createdChatID == chatId
        let returningToEmptyEditor = origin == .apiHuman && !fresh && chatId.map { target in
            !target.isEmpty && draftComposerSessionID != target && messageText.isEmpty
                && attachmentStore.attachedFiles.isEmpty && attachmentStore.attachedImages.isEmpty
                && messageStore.hasLoadedMessages(sessionID: target)
                && appState.environment.drafts.load(sessionID: target) == ChatDraftWriter.Snapshot()
        } == true
        let needsEditorRebinding = fresh || returningToEmptyEditor
        if needsEditorRebinding, let chatId, !chatId.isEmpty {
            parkQueuedEditIfLeaving(for: chatId)
            // A known empty destination needs no late hydration that would
            // invalidate this launch while switching back to a cached chat.
            pendingDraftHydration = nil
            unresolvedDraftHydration = nil
            assignDraftComposer(to: chatId)
        }
        return needsEditorRebinding
    }

    /// - Input: chat whose draft is being restored.
    /// - Output: none; restores text and attachments only to that chat.
    /// - What: loads off the UI actor; pending edits take priority over the disk snapshot,
    ///   and a read failure never overwrites the composer with empty values.
    /// - Dependencies: `ChatDraftWriter`, `ChatDraftPayload`, the current session.
    package func loadDraft(for sessionID: String?) {
        // The first API launch already bound its empty editor synchronously.
        // SwiftUI can now deliver onChange before the detached handoff claims it.
        if let sessionID, let launch = pendingComposerLaunch,
           launch.boundFreshAPIEditor, launch.sessionID == sessionID,
           draftComposerSessionID == sessionID, messageStore.currentSessionID == sessionID { return }
        parkQueuedEditIfLeaving(for: sessionID)
        // A same-chat refresh also retires the preceding editor binding.
        if WorkspaceSceneSelectionScope.sameBytes(draftComposerSessionID, sessionID) {
            draftEditorEpoch = UUID()
        }
        assignDraftComposer(to: sessionID)
        guard let sessionID, !sessionID.isEmpty else {
            pendingDraftHydration = nil
            unresolvedDraftHydration = nil
            return
        }
        let writer = appState.environment.drafts
        let owner = draftHydrationOwner(sessionID: sessionID)
        pendingDraftHydration = owner
        unresolvedDraftHydration = owner
        guard writer.hasExplicitDatabaseOwner(appState.databaseBridge.db) else {
            finishDraftHydration(owner)
            return
        }
        refreshDraftWriteStatus(sessionID: sessionID)
        let startingText = messageText
        let startingImages = attachmentStore.attachedImages.map(\.id)
        let startingFiles = attachmentStore.attachedFiles
        Task {
            let loaded = await Task.detached(priority: .utility) { writer.load(sessionID: sessionID) }.value
            // An earlier load must not clear or publish over a successor,
            // even when both target the same chat ID after an A→B→A visit.
            guard pendingDraftHydration == owner else { return }
            var restored = false
            defer { finishDraftHydration(owner, restored: restored) }
            guard currentDraftHydrationOwner(owner, sessionID: sessionID) else { return }
            refreshDraftWriteStatus(sessionID: sessionID)
            let currentFiles = attachmentStore.attachedFiles
            guard WorkspaceSceneSelectionScope.sameBytes(messageText, startingText),
                  attachmentStore.attachedImages.map(\.id) == startingImages,
                  startingFiles.count == currentFiles.count,
                  zip(startingFiles, currentFiles).allSatisfy({ pair in
                      pair.0.id == pair.1.id && WorkspaceSceneSelectionScope.sameBytes(pair.0.path, pair.1.path)
                  }) else { return }
            guard let snapshot = writer.snapshotToRestore(sessionID: sessionID, loaded: loaded) else { return }
            let decoded = ChatDraftPayload.decode(snapshot.attachmentsJSON)
            isRestoringDraft = true
            hydratedDraft = ChatDraftWriter.makeSnapshot(
                text: snapshot.text ?? "", images: decoded.images, files: decoded.files)
            messageText = snapshot.text ?? ""
            attachmentStore.restoreDraftAttachments(images: decoded.images, files: decoded.files)
            isRestoringDraft = false
            restored = true
        }
    }

    /// - Input: the exact requested chat and current backend/feed/bridge.
    /// - Output: denial-only receipt for the outstanding asynchronous load.
    /// - What: capture a unique read epoch and prepared SQLite schema identity.
    /// - Dependencies: MessageStore, AppState and LocalCommandStorageStamp.
    private func draftHydrationOwner(sessionID: String) -> DraftHydrationReceipt {
        let bridge = appState.databaseBridge
        let storage = bridge.db.startupReadReceipt.flatMap {
            bridge.db.localCommandStorageStamp(expectedGeneration: $0)
        }
        return DraftHydrationReceipt(sessionBytes: Data(sessionID.utf8),
            backendVisit: appState.workspaceSceneBackendVisit, feedVisit: messageStore.partsHydrationVisitID,
            bridgeIdentity: ObjectIdentifier(bridge), storage: storage)
    }

    /// - Input: the captured pending receipt and original chat.
    /// - Output: true only while its exact feed/backend/connection are unchanged.
    /// - What: refuse stale publication after a session, bridge or schema change.
    /// - Dependencies: WorkspaceSceneSelectionScope and read-only storage stamp.
    private func currentDraftHydrationOwner(_ owner: DraftHydrationReceipt, sessionID: String) -> Bool {
        let bridge = appState.databaseBridge
        guard owner.sessionBytes == Data(sessionID.utf8),
              WorkspaceSceneSelectionScope.sameBytes(messageStore.currentSessionID, sessionID),
              WorkspaceSceneSelectionScope.sameBytes(draftComposerSessionID, sessionID),
              WorkspaceSceneSelectionScope.sameBytes(appState.selectedSession?.id, sessionID),
              owner.backendVisit == appState.workspaceSceneBackendVisit,
              owner.feedVisit == messageStore.partsHydrationVisitID,
              owner.bridgeIdentity == ObjectIdentifier(bridge),
              (messageStore.dbBridge as? DatabaseBridge) === bridge,
              let storage = owner.storage else { return false }
        return bridge.db.localCommandStorageStamp(expectedGeneration: storage.generation) == storage
    }

    /// - Input: one asynchronous read's original receipt and whether it established a baseline.
    /// - Output: none; clear only that exact still-pending request.
    /// - What: a failed or stale completion remains unavailable for external commands.
    /// - Dependencies: pendingDraftHydration and unresolvedDraftHydration.
    func finishDraftHydration(_ owner: DraftHydrationReceipt, restored: Bool = false) {
        guard pendingDraftHydration == owner else { return }
        pendingDraftHydration = nil
        if restored && unresolvedDraftHydration == owner {
            unresolvedDraftHydration = nil
        }
    }

    /// - Input: the actual mounted text editor and its exact scene/feed visit.
    /// - Output: normal text binding; a genuine current text edit establishes a new local baseline.
    /// - What: delayed editor callbacks cannot replace a newer read or an old storage stamp.
    ///   Ordinary resolved typing avoids ownership work; unprepared storage remains command-denied.
    /// - Dependencies: commandPresentationOwner and the native composer text binding.
    var draftTextEditingBinding: Binding<String> {
        let chat = messageStore.currentSessionID
        let visit = appState.workspaceSceneBackendVisit
        let feedVisit = messageStore.partsHydrationVisitID
        let bridge = ObjectIdentifier(appState.databaseBridge)
        let attachment = workspacePanelVisibility?.livePresentationID
        let epoch = draftEditorEpoch
        let hydration = unresolvedDraftHydration
        return Binding(get: { messageText }, set: { text in
            // The read epoch survives successful hydration. An old native
            // closure must not regain authority when the pending read clears.
            guard draftEditorEpoch == epoch, !isRestoringDraft,
                  WorkspaceSceneSelectionScope.sameBytes(chat, messageStore.currentSessionID),
                  appState.workspaceSceneBackendVisit == visit,
                  messageStore.partsHydrationVisitID == feedVisit,
                  ObjectIdentifier(appState.databaseBridge) == bridge,
                  workspacePanelVisibility?.livePresentationID == attachment else { return }
            guard let unresolved = unresolvedDraftHydration else {
                messageText = text
                return
            }
            // A preselected ordinary chat may mount before its draft owner
            // has been initialized. Preserve its existing resolved typing;
            // only unresolved hydration needs the exact draft-owner match.
            guard hydration == unresolved,
                  WorkspaceSceneSelectionScope.sameBytes(chat, draftComposerSessionID),
                  !WorkspaceSceneSelectionScope.sameBytes(messageText, text) else { return }
            // Without a prepared receipt the editor can still retain its own
            // local input, but cannot reopen external command admission.
            guard let storage = unresolved.storage else {
                messageText = text
                return
            }
            // Only changed input during unresolved hydration performs this
            // check. Reuse the current owner stamp where available, without
            // querying SQLite during view construction or resolved typing.
            let owner = commandPresentationOwner()
            let currentStorage = owner?.storage ?? appState.databaseBridge.db
                .localCommandStorageStamp(expectedGeneration: storage.generation)
            guard currentStorage == storage else { return }
            messageText = text
            guard draftEditorEpoch == epoch, unresolvedDraftHydration == unresolved,
                  let owner, owner.storage == storage,
                  WorkspaceSceneSelectionScope.sameBytes(chat, owner.scope.chatID),
                  WorkspaceSceneSelectionScope.sameBytes(chat, draftComposerSessionID),
                  owner.backendVisit == visit, owner.feedVisitID == feedVisit,
                  owner.bridgeIdentity == bridge, owner.attachmentID == attachment else { return }
            pendingDraftHydration = nil
            unresolvedDraftHydration = nil
        })
    }

    /// - Input: the newly selected chat.
    /// - Output: none; detaches the previous chat's text and attachments from the visible editor.
    /// - What: a pending or failed read for a new chat must not leave the other chat's draft
    ///   in an editor that could submit it under the new chat ID.
    /// - Dependencies: the composers' draft owner, text and attachments.
    func assignDraftComposer(to sessionID: String?) {
        guard !WorkspaceSceneSelectionScope.sameBytes(draftComposerSessionID, sessionID) else { return }
        draftEditorEpoch = UUID()
        isRestoringDraft = true
        draftComposerSessionID = sessionID
        hydratedDraft = ChatDraftWriter.Snapshot()
        messageText = ""
        attachmentStore.restoreDraftAttachments(images: [], files: [])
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
        if heldComposerDestinationEmpty, let held = heldComposerDrafts.first(where: { $0.canRestore(self) }) {
            HStack {
                Label(L.t("A draft was held before sending."), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.mimo.warning)
                Spacer(minLength: 8)
                Button(L.t("Restore draft")) { restoreHeldComposerDraft(held.id) }
                    .disabled(!heldComposerDestinationEmpty)
            }
            .interfaceFont(size: 12)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .accessibilityIdentifier("composerHeldDraft")
        }
    }

    var heldComposerDestinationEmpty: Bool {
        messageText.isEmpty && attachmentStore.attachedFiles.isEmpty && attachmentStore.attachedImages.isEmpty
            && pendingComposerLaunch == nil && !composerHoldsQueuedMessage
    }

    /// - Input: explicitly chosen held draft ID.
    /// - Output: a restored original composer, never a delivery.
    /// - What: do not overwrite newer input or restore into another chat/project/database.
    /// - Dependencies: retained draft owner, original attachments and existing draft persistence.
    func restoreHeldComposerDraft(_ id: UUID) {
        guard heldComposerDestinationEmpty, let index = heldComposerDrafts.firstIndex(where: { $0.id == id }),
              heldComposerDrafts[index].revalidateRestore(self) else { return }
        let draft = heldComposerDrafts.remove(at: index).draft
        messageText = draft.text
        attachmentStore.replaceFiles(draft.files)
        attachmentStore.replaceImages(draft.images)
        saveDraftImmediately()
    }

    /// - Input: chat that started an operation.
    /// - Output: none; update the warning if this chat is still selected.
    /// - What: a completed background write may only change the visible notice for its own chat.
    /// - Dependencies: `ChatDraftWriter.hasFailedWrite`, the current session.
    func refreshDraftWriteStatus(sessionID: String) {
        guard WorkspaceSceneSelectionScope.sameBytes(messageStore.currentSessionID, sessionID) else { return }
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
              WorkspaceSceneSelectionScope.sameBytes(draftComposerSessionID, sessionID) else { return }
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
