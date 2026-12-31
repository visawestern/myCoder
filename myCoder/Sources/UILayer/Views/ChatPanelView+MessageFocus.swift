import SwiftUI
import Foundation

/// The exact UI authority captured at the admitted focus landing. It stays
/// local to this panel until either a fresh measured row or cancellation.
package struct FocusLandingAuthority {
    let reveal: ChatScrollTracking.FocusReveal
    let request: MessageFocusRequest
    let presentationTicket: PassiveStructuralPanelRuntime.NavigationAuthority?
    let inlineTarget: OrdinaryInlineReadingTarget?
}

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
        guard hasPendingFocusInCurrentChat else {
            if scrollTracking.hasFocusIntent(request.id) { retirePendingMessageFocus(request.id, cancelRead: true) }
            return
        }
        let context = readingJumpContext
        guard scrollTracking.isReadingDocumentReady(context.document) else { return }
        guard scrollTracking.admitFocusIntent(request.id, context: context), !chatScrollBridge.isLiveScrolling else {
            retirePendingMessageFocus(request.id, cancelRead: true)
            return
        }
        // The native document may become ready before the deferred session
        // observer cancels the old reader's jump. Retain the original input
        // receipt above, but do not start a landing until that reset ran.
        guard !messageStore.isLoadingMessages,
              scrolledSessionID?.utf8.elementsEqual(request.sessionID.utf8) == true else { return }
        if let active = scrollTracking.focusReveal {
            if active.request == request.id {
                if !stillOwnsReadingJump(active.jump) { retirePendingMessageFocus(request.id, cancelRead: true) }
                return
            }
            retirePendingMessageFocus(active.request, cancelRead: true)
        }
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
        if requestStructuralNavigation(targetID: request.messageID, intent: .focus(request.id), proxy: proxy) {
            expireUnhandedStructuralFocus(request.id)
            return
        }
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
    /// - Output: pending focus remains owned until its actual row intersects the live viewport.
    /// - What: issue a bounded native landing, not a successful acknowledgement on proxy invocation.
    /// - Dependencies: exact owner/input receipt, `releaseTailFollow` and current source.
    package func revealFocusedMessage(_ request: MessageFocusRequest, proxy: ScrollViewProxy,
                                      presentationTicket: PassiveStructuralPanelRuntime.NavigationAuthority? = nil,
                                      readingJump: ChatScrollTracking.ReadingJump? = nil,
                                      inlineTarget: OrdinaryInlineReadingTarget? = nil) {
        guard structuralNavigationStillPublished(presentationTicket),
              inlineTarget.map({ readingTargetIsCurrent(request.messageID, inline: $0) }) != false,
              appState.messageFocusRequest?.id == request.id, hasPendingFocusInCurrentChat,
              scrollTracking.focusReveal?.request != request.id,
              let jump = readingJump ?? scrollTracking.beginReadingJump(context: readingJumpContext),
              stillOwnsReadingJump(jump) else { return }
        let reveal = scrollTracking.beginFocusReveal(request: request.id, jump: jump)
        let authority = FocusLandingAuthority(reveal: reveal, request: request,
                                              presentationTicket: presentationTicket, inlineTarget: inlineTarget)
        focusLandingAuthority = authority
        focusGeometryRequest = UUID()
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
        // LazyVStack may not have materialized an arbitrary target yet.
        // Deanimated retries match the normal navigator and stop immediately
        // at a confirmed intersection or any newer native reader input.
        for delay in [0.05, 0.25, 0.6, 1.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard scrollTracking.focusReveal == reveal,
                      appState.messageFocusRequest?.id == request.id else { return }
                guard focusLandingIsCurrent(authority) else {
                    retirePendingMessageFocus(request.id, cancelRead: true)
                    return
                }
                if focusRowIsVisible(reveal) {
                    retirePendingMessageFocus(request.id)
                    return
                }
                if delay == 1.0 {
                    retirePendingMessageFocus(request.id)
                    reportFailedFocus()
                    return
                }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(request.messageID, anchor: .center) }
                // A synchronous preference callback can acknowledge the exact
                // row while scrollTo runs. Never resurrect that retired landing
                // or overwrite a successor's measurement.
                guard focusLandingIsCurrent(authority) else { return }
                // Otherwise demand a fresh measurement from the resulting
                // lazy body, not a pre-jump frame.
                scrollTracking.reportFocusRevealFrame(nil, reveal: reveal)
                focusGeometryRequest = UUID()
            }
        }
    }

    /// - Input: exact request handed to structural navigation.
    /// - Output: retire only that still-unhanded request after the bounded publication window.
    /// - What: a canceled structural body cannot reserve the focus/paging gate forever.
    /// - Dependencies: original admitted intent, current owner and no active landing/seek.
    private func expireUnhandedStructuralFocus(_ id: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            guard appState.messageFocusRequest?.id == id, scrollTracking.focusReveal?.request != id,
                  scrollTracking.focusRead?.request != id else { return }
            let stillCurrent = scrollTracking.hasFocusIntent(id, context: readingJumpContext)
                && hasPendingFocusInCurrentChat && !chatScrollBridge.isLiveScrolling
            retirePendingMessageFocus(id, cancelRead: true)
            if stillCurrent { reportFailedFocus() }
        }
    }

    /// - Input: the just-retired request failed to land in the current view.
    /// - Output: an honest localized notice, never an assertion of missing history.
    /// - What: a successor request must not receive its predecessor's failure.
    /// - Dependencies: exact current pending token check.
    private func reportFailedFocus() {
        guard appState.messageFocusRequest == nil else { return }
        appState.shellActionNotice = L.t("Could not reveal the requested message.")
        appState.shellActionNoticeTone = .error
    }

    /// - Input: this panel's current pending focus request and selected chat.
    /// - Output: whether automatic opening/paging must wait for the same request.
    /// - What: unrelated sessions and real local input keep their existing behavior.
    /// - Dependencies: byte-exact current session and request.
    var hasPendingFocusInCurrentChat: Bool {
        guard let request = appState.messageFocusRequest else { return false }
        return messageStore.currentSessionID?.utf8.elementsEqual(request.sessionID.utf8) == true
            && appState.selectedSession?.id.utf8.elementsEqual(request.sessionID.utf8) == true
    }

    /// - Input: active exact focus attempt and pending request.
    /// - Output: a single geometry measurement target for the normal row renderer.
    /// - What: assistant/tool rows are also measurable, without expanding navigator geometry.
    /// - Dependencies: active nonce and current chat.
    var pendingFocusGeometryTarget: ChatFocusGeometryTarget? {
        guard hasPendingFocusInCurrentChat, let request = appState.messageFocusRequest,
              let reveal = scrollTracking.focusReveal, reveal.request == request.id,
              let measurement = focusGeometryRequest else { return nil }
        return .init(nonce: reveal.id, measurement: measurement,
                     sourceRevision: passiveStructuralRuntime.sourceRevision, messageID: request.messageID)
    }

    /// - Input: fresh preference from the actual current reader.
    /// - Output: only the matching reveal's one current frame, or no frame.
    /// - What: detached, ambiguous and stale preference packets cannot acknowledge focus.
    /// - Dependencies: exact mount, nonce, message and current native reading context.
    func reportFocusGeometry(_ frames: [ChatFocusGeometryFrame], mountID: UUID) {
        guard scrollTracking.readingMount == mountID,
              let reveal = scrollTracking.focusReveal, stillOwnsReadingJump(reveal.jump),
              let target = pendingFocusGeometryTarget else { return }
        let matches = frames.filter {
            $0.target.nonce == target.nonce && $0.target.measurement == target.measurement
                && $0.target.sourceRevision == target.sourceRevision
                && $0.target.messageID.utf8.elementsEqual(target.messageID.utf8)
        }
        guard matches.count == 1,
              let geometry = chatScrollBridge.readingGeometry(owner: scrollTracking, mountID: mountID),
              geometry.document == readingJumpContext.document else {
            scrollTracking.reportFocusRevealFrame(nil, reveal: reveal)
            return
        }
        let receipt = ChatScrollTracking.FocusRevealFrame(
            rect: matches[0].rect, measurement: target.measurement, sourceRevision: target.sourceRevision,
            documentSize: geometry.documentSize, viewportSize: geometry.viewportSize)
        scrollTracking.reportFocusRevealFrame(receipt, reveal: reveal)
        // A fresh actual target can already intersect the native clip now.
        // Waiting for a timer to revisit this receipt would reject it after
        // LazyVStack revises unrelated estimated heights. Acknowledge only
        // the exact original inline/structural/reading authority and current
        // native geometry in this same non-suspending preference callback.
        if let authority = focusLandingAuthority, authority.reveal == reveal,
           focusLandingIsCurrent(authority), focusRowIsVisible(reveal) {
            retirePendingMessageFocus(authority.request.id)
        }
    }

    /// - Input: the exact original admitted UI landing.
    /// - Output: current same request, displayed source and native reader authority.
    /// - What: both immediate measured acknowledgement and delayed retry share this gate.
    /// - Dependencies: byte-exact request, current scene/input, structural and inline receipts.
    private func focusLandingIsCurrent(_ authority: FocusLandingAuthority) -> Bool {
        let request = authority.request
        guard focusLandingAuthority?.reveal == authority.reveal,
              scrollTracking.focusReveal == authority.reveal,
              let pending = appState.messageFocusRequest, pending.id == request.id,
              pending.sessionID.utf8.elementsEqual(request.sessionID.utf8),
              pending.messageID.utf8.elementsEqual(request.messageID.utf8),
              hasPendingFocusInCurrentChat, stillOwnsReadingJump(authority.reveal.jump),
              structuralNavigationStillPublished(authority.presentationTicket),
              readingTargetIsCurrent(request.messageID, inline: authority.inlineTarget) else { return false }
        return true
    }

    /// - Input: exact still-owned landing and its freshly reported frame.
    /// - Output: actual positive intersection with the live native clip.
    /// - What: a loaded row, lazy prefetch or issued proxy alone is not success.
    /// - Dependencies: matching native document and current measured geometry.
    private func focusRowIsVisible(_ reveal: ChatScrollTracking.FocusReveal) -> Bool {
        guard scrollTracking.focusReveal == reveal, let receipt = scrollTracking.focusRevealFrame,
              receipt.measurement == focusGeometryRequest,
              receipt.sourceRevision == passiveStructuralRuntime.sourceRevision,
              stillOwnsReadingJump(reveal.jump), let mountID = scrollTracking.readingMount,
              let geometry = chatScrollBridge.readingGeometry(owner: scrollTracking, mountID: mountID),
              geometry.document == readingJumpContext.document,
              receipt.documentSize == geometry.documentSize,
              receipt.viewportSize == geometry.viewportSize else { return false }
        let frame = receipt.rect
        return frame.minY.isFinite && frame.maxY.isFinite && frame.width > 0 && frame.height > 0
            && geometry.offsetY.isFinite && geometry.viewportSize.height > 0
            && frame.maxY > geometry.offsetY && frame.minY < geometry.offsetY + geometry.viewportSize.height
    }

    /// Фокус на сообщение, которого нет в ленте: лента — окно (W1), поэтому
    /// она догружается страницами до цели; не нашлось — честный отказ.
    /// - Input: запрос фокуса и proxy ленты.
    /// - Output: нет; запущена одна задача догрузки до цели, затем показ или отказ.
    /// - What: второй запрос, пока идёт догрузка, игнорируется.
    /// - Dependencies: `seekMessage`, `MessageFocusLogic`, `revealFocusedMessage`.
    package func loadOlderPagesForFocus(_ request: MessageFocusRequest, proxy: ScrollViewProxy) {
        guard focusLoadingTask == nil, !messageStore.isLoadingOlder,
              appState.messageFocusRequest?.id == request.id, hasPendingFocusInCurrentChat else { return }
        releaseTailFollow()
        guard let jump = scrollTracking.beginReadingJump(context: readingJumpContext) else { return }
        let read = scrollTracking.beginFocusRead(request: request.id, jump: jump)
        focusLoadingTask = Task { @MainActor in
            defer { finishPendingFocusRead(read, proxy: proxy) }
            let mayApply: @MainActor () -> Bool = {
                !Task.isCancelled && scrollTracking.focusRead == read && stillOwnsReadingJump(jump)
                    && appState.messageFocusRequest?.id == request.id && hasPendingFocusInCurrentChat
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
        // A genuine local cancellation must not re-arm the deferred default
        // opening jump when its token disappears before the first landing.
        scrollTracking.pendingOpeningTail = nil
        retirePendingMessageFocus(pending.id, cancelRead: true)
    }

    /// - Input: exact pending request token and whether its seek needs cancellation.
    /// - Output: no later repositioning for that request; newer requests are untouched.
    /// - What: retire the reading receipt and current request together.
    /// - Dependencies: AppState's exact request check and owned focus read.
    private func retirePendingMessageFocus(_ id: UUID, cancelRead: Bool = false) {
        if scrollTracking.focusReveal?.request == id { focusGeometryRequest = nil }
        if focusLandingAuthority?.request.id == id { focusLandingAuthority = nil }
        // A failed/unhanded eager publication also retains its own lease;
        // retire only this request, never a navigator or successor focus.
        if let pending = passiveStructuralRuntime.pendingNavigation,
           case .focus(let requestID) = pending.intent, requestID == id {
            passiveStructuralRuntime.pendingNavigation = nil
        }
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
            // The asynchronous seek can finish before the exact native row
            // lands. Its active reveal, not this defer, consumes the request.
            if scrollTracking.focusReveal?.request != read.request { retirePendingMessageFocus(read.request) }
        } else if scrollTracking.ownsReadingVisit(read.jump, context: readingJumpContext) {
            applyPendingMessageFocus(proxy: proxy)
        }
    }
}
