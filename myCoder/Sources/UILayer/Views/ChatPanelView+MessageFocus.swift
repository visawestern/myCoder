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
        guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID) else { return }
        guard !messageStore.isLoadingMessages else { return }

        notePassiveStructuralInteraction(lazyNavigationTargetID: request.messageID)
        if requestStructuralNavigation(targetID: request.messageID, intent: .focus(request.id), proxy: proxy) { return }
        if MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) {
            revealFocusedMessage(request, proxy: proxy)
            return
        }
        guard messageStore.hasMoreMessages else {
            appState.clearMessageFocus(id: request.id)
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
                                      presentationTicket: PassiveStructuralPanelRuntime.NavigationAuthority? = nil) {
        guard structuralNavigationStillPublished(presentationTicket) else { return }
        appState.clearMessageFocus(id: request.id)
        releaseTailFollow()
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
                guard structuralNavigationStillPublished(presentationTicket),
                      messageStore.currentSessionID == request.sessionID,
                      MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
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
        guard focusLoadingTask == nil else { return }
        // S11: подгрузка до цели — уже уход от низа; стрим не тянет вниз.
        releaseTailFollow()
        focusLoadingTask = Task { @MainActor in
            defer { focusLoadingTask = nil }
            guard let sessionID = messageStore.currentSessionID else { return }
            _ = await seekMessage(request.messageID, sessionID: sessionID)
            guard messageStore.currentSessionID == sessionID else { return }
            guard MessageFocusLogic.applies(request, to: messageStore.currentSessionID),
                  MessageFocusLogic.isLoaded(messageID: request.messageID, in: messageStore.messages) else {
                appState.clearMessageFocus(id: request.id)
                appState.shellActionNotice = "This tool call is no longer in the chat history."
                appState.shellActionNoticeTone = .error
                return
            }
            revealFocusedMessage(request, proxy: proxy)
        }
    }
}
