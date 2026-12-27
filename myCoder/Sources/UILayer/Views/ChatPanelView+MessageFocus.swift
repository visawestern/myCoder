import SwiftUI
import Foundation

extension ChatPanelView {
    // MARK: - Notification focus (open the exact tool-call message)

    /// Applies a pending "show this message" request once its chat is loaded.
    /// The target may sit before the loaded tail; in that case older pages are
    /// fetched first instead of silently doing nothing.
    /// - Input: proxy ленты.
    /// - Output: нет; запрос фокуса выполнен, отложен до догрузки страниц или снят с
    ///   сообщением, что вызова в истории нет.
    /// - What: ждёт загрузки нужного чата; цель вне ленты догружается.
    /// - Dependencies: `MessageFocusLogic`, `revealFocusedMessage`, `loadOlderPagesForFocus`.
    package func applyPendingMessageFocus(proxy: ScrollViewProxy) {
        guard let request = appState.messageFocusRequest else { return }
        guard messageStore.currentSessionID?.utf8.elementsEqual(request.sessionID.utf8) == true else {
            if scrollTracking.hasFocusIntent(request.id) { retirePendingMessageFocus(request.id, cancelRead: true) }
            return
        }
        let context = readingJumpContext
        guard scrollTracking.isReadingDocumentReady(context.document) else { return }
        guard scrollTracking.admitFocusIntent(request.id, context: context), !chatScrollBridge.isLiveScrolling else {
            retirePendingMessageFocus(request.id, cancelRead: true)
            return
        }
        guard !messageStore.isLoadingMessages else { return }
        if let active = scrollTracking.focusRead {
            if active.request == request.id, scrollTracking.ownsReadingVisit(active.jump, context: context) { return }
            focusLoadingTask?.cancel()
            // Wait for this workspace's existing network pagination to unwind.
            guard !messageStore.isLoadingOlder else { return }
            if scrollTracking.finishFocusRead(active) { focusLoadingTask = nil }
        }

        notePassiveStructuralInteraction(lazyNavigationTargetID: request.messageID)
        if let inline = captureMountedInlineReadingTarget(request.messageID) {
            inlineHistory.interrupt()
            revealFocusedMessage(request, proxy: proxy, inlineTarget: inline)
            return
        }
        if requestStructuralNavigation(targetID: request.messageID, intent: .focus(request.id), proxy: proxy) { return }
        if MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) {
            revealFocusedMessage(request, proxy: proxy)
            return
        }
        guard messageStore.hasMoreMessages else {
            retirePendingMessageFocus(request.id)
            appState.shellActionNotice = "This tool call is no longer in the chat history."
            appState.shellActionNoticeTone = .error
            return
        }
        loadOlderPagesForFocus(request, proxy: proxy)
    }

    /// - Input: запрос фокуса и proxy ленты.
    /// - Output: нет; запрос снят, следование за низом выключено, сообщение
    ///   подсвечено на 2,6 с и прокручено в центр.
    /// - What: прокрутка повторяется трижды, пока LazyVStack раскладывает строку.
    /// - Dependencies: `releaseTailFollow`, `MessageFocusLogic.isLoaded`.
    package func revealFocusedMessage(_ request: MessageFocusRequest, proxy: ScrollViewProxy,
                                      presentationTicket: PassiveStructuralPanelRuntime.NavigationAuthority? = nil,
                                      readingJump: ChatScrollTracking.ReadingJump? = nil,
                                      inlineTarget: OrdinaryInlineReadingTarget? = nil) {
        guard structuralNavigationStillPublished(presentationTicket),
              inlineTarget.map({ readingTargetIsCurrent(request.messageID, inline: $0) }) != false,
              appState.messageFocusRequest?.id == request.id,
              let jump = readingJump ?? scrollTracking.beginReadingJump(context: readingJumpContext),
              stillOwnsReadingJump(jump) else { return }
        retirePendingMessageFocus(request.id)
        releaseTailFollow(invalidatingReadingJump: false)
        highlightedMessageID = request.messageID
        highlightClearTask?.cancel()
        highlightClearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            if highlightedMessageID == request.messageID {
                highlightedMessageID = nil
            }
        }
        // LazyVStack needs a beat to lay the target row out; retry a few
        // times instead of scrolling once into an empty slot.
        for delay in [0.05, 0.25, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard stillOwnsReadingJump(jump), structuralNavigationStillPublished(presentationTicket),
                      appState.messageFocusRequest == nil,
                      messageStore.currentSessionID?.utf8.elementsEqual(request.sessionID.utf8) == true,
                      readingTargetIsCurrent(request.messageID, inline: inlineTarget) else {
                    return
                }
                withAnimation(.easeOut(duration: 0.25)) {
                    proxy.scrollTo(request.messageID, anchor: .center)
                }
            }
        }
    }

    /// Фокус на сообщение, которого нет в ленте: лента — окно (W1), поэтому
    /// она догружается страницами до цели; не нашлось — честный отказ.
    /// - Input: запрос фокуса и proxy ленты.
    /// - Output: нет; запущена одна задача догрузки до цели, затем показ или отказ.
    /// - What: второй запрос, пока идёт догрузка, игнорируется.
    /// - Dependencies: `seekMessage`, `MessageFocusLogic`, `revealFocusedMessage`.
    package func loadOlderPagesForFocus(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        guard focusLoadingTask == nil, !messageStore.isLoadingOlder else { return }
        releaseTailFollow()
        guard let jump = scrollTracking.beginReadingJump(context: readingJumpContext) else { return }
        let read = scrollTracking.beginFocusRead(request: request.id, jump: jump)
        focusLoadingTask = Task { @MainActor in
            defer { finishPendingFocusRead(read, proxy: proxy) }
            let mayApply: @MainActor () -> Bool = {
                !Task.isCancelled && scrollTracking.focusRead == read && stillOwnsReadingJump(jump)
                    && appState.messageFocusRequest?.id == request.id
            }
            guard mayApply() else { return }
            _ = await seekMessage(request.messageID, sessionID: request.sessionID, mayApply: mayApply)
            guard mayApply() else { return }
            guard readingTargetIsCurrent(request.messageID, inline: nil) else {
                retirePendingMessageFocus(request.id)
                if appState.messageFocusRequest == nil {
                    appState.shellActionNotice = "This tool call is no longer in the chat history."
                    appState.shellActionNoticeTone = .error
                }
                return
            }
            revealFocusedMessage(request, proxy: proxy, readingJump: jump)
        }
    }

    /// - Input: this reader's latest native snapshot, implicitly read from its bridge.
    /// - Output: only a pending request whose original input/owner expired is retired.
    /// - What: don't replay it after the user moved or the source visit changed.
    /// - Dependencies: exact arrival receipt for this request (layout-only ticks leave it intact).
    func retireStaleFocusIntent() {
        guard let pending = appState.messageFocusRequest, scrollTracking.hasFocusIntent(pending.id),
              chatScrollBridge.isLiveScrolling
                || !scrollTracking.hasFocusIntent(pending.id, context: readingJumpContext) else { return }
        retirePendingMessageFocus(pending.id, cancelRead: true)
    }

    /// - Input: explicit navigation or a native mouse click from this reader.
    /// - Output: canceled retry and only the matching pending chat focus.
    /// - What: competing input can invalidate structural focus even without a scroll offset change.
    /// - Dependencies: current chat, exact request token and owned seek.
    func cancelReadingNavigationForLocalInput() {
        scrollTracking.cancelReadingJump()
        guard let pending = appState.messageFocusRequest,
              messageStore.currentSessionID?.utf8.elementsEqual(pending.sessionID.utf8) == true else { return }
        retirePendingMessageFocus(pending.id, cancelRead: true)
    }

    /// - Input: exact pending request token and whether its seek needs cancellation.
    /// - Output: no later repositioning for that request; newer requests are untouched.
    /// - What: retire the reading receipt and current request together.
    /// - Dependencies: AppState's exact request check and owned focus read.
    private func retirePendingMessageFocus(_ id: UUID, cancelRead: Bool = false) {
        scrollTracking.retireFocusIntent(id)
        if cancelRead, scrollTracking.focusRead?.request == id { focusLoadingTask?.cancel() }
        appState.clearMessageFocus(id: id)
    }

    /// - Input: exact completed or canceled focus seek and original proxy.
    /// - Output: own task retired, with only a newer request reconsidered.
    /// - What: never clear a successor or invoke an old reader across visits.
    /// - Dependencies: focus read token and active native binding.
    private func finishPendingFocusRead(_ read: ChatScrollTracking.FocusRead, proxy: ScrollViewProxy) {
        guard scrollTracking.finishFocusRead(read) else { return }
        focusLoadingTask = nil
        guard let pending = appState.messageFocusRequest else { return }
        if pending.id == read.request {
            retirePendingMessageFocus(read.request)
        } else if scrollTracking.ownsReadingVisit(read.jump, context: readingJumpContext) {
            applyPendingMessageFocus(proxy: proxy)
        }
    }
}
