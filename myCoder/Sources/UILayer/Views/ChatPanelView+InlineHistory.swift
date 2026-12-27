import AppKit
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

@MainActor
package struct OrdinaryInlineRows {
    let feed: ChatFeedSnapshot
    let markers: [String: PassiveInlineHistoryPresentation.Entry]
    let stamp: PassiveLazyPrependStamp
    let registry: PassiveLazyRowRegistry
    let hydration: MessagePartsHydrationAction?
}

extension ChatPanelView {
    /// - Input: Stamp of the current lazy document.
    /// - Output: The normal message pipeline applied to the joint prefix and raw suffix.
    /// - What: Run thinking folds, separators and actions across the seam exactly once.
    /// - Dependencies: ChatFeedRenderLogic and current native page.
    func ordinaryInlineRows(stamp: PassiveLazyPrependStamp?) -> OrdinaryInlineRows? {
        guard let page = inlineHistory.page(stamp: stamp), let request = inlineHistory.request,
              ordinaryLatestTenCaptureIsCurrent(request.capture, allowOwnPaging: false) else { return nil }
        let prefix = inlineHistory.rows
        let markers = Dictionary(page.entries.map { ($0.row.messageID, $0) }, uniquingKeysWith: { a, _ in a })
        guard markers.count == prefix.count, messageStore.messages.allSatisfy({ markers[$0.id] == nil }) else { return nil }
        return .init(feed: ChatFeedRenderLogic.snapshot(from: prefix + messageStore.messages), markers: markers,
                     stamp: page.previewStamp, registry: inlineHistory.transaction.previewRegistry,
                     hydration: inlineHistory.hydration(for: page) {
                         ordinaryLatestTenCaptureIsCurrent(request.capture, allowOwnPaging: false)
                     })
    }

    /// - Input: Current lazy publication and the one ordinary ScrollViewReader.
    /// - Output: Metadata read independent of navigation and a one-shot native page acknowledgment.
    /// - What: Begin on the first stable tail, including a late transition out of loading.
    /// - Dependencies: Scene-local source, PassiveInlineHistoryState and the mount lease.
    func inlineHistoryLifecycle<Content: View>(_ content: Content, publication: PassiveLazyPrependRuntime.Publication?,
                                               proxy: ScrollViewProxy) -> some View {
        let stamp = publication?.stamp
        let eligible = stamp != nil && messageStore.messages.count <= ChatWindowLogic.initialTail
            && ordinaryLatestTenMayNeedProof
        let active = eligible ? stamp : nil
        let pageID = inlineHistory.page(stamp: active)?.id
        return content
            .task(id: active) {
                guard !Task.isCancelled, passiveLazyPrepend.registry.stamp == stamp else { return }
                guard let active, let holder = workspacePassiveVisualHistory, let capture = ordinaryLatestTenCapture(),
                      capture.nativeStamp == active else {
                    inlineHistory.leave()
                    return
                }
                await inlineHistory.prepare(.init(holder: holder, capture: capture, includePreviewText: false)) {
                    ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false)
                }
            }
            .onChange(of: pageID) { _, next in
                guard let next, let capture = inlineHistory.request?.capture, capture.nativeStamp == stamp else { return }
                inlineHistory.transaction.acknowledgeInlineBody(pageID: next, isCurrent: {
                    ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false)
                }, proxy: { target, anchor in
                    switch target {
                    case .canonical(let id): proxy.scrollTo(id, anchor: anchor)
                    case .preview(let key): proxy.scrollTo(String(decoding: key.messageID, as: UTF8.self), anchor: anchor)
                    }
                })
            }
            .onDisappear {
                if let stamp { inlineHistory.leave(stamp: stamp) }
            }
    }

    /// - Input: Native activity for the current scroll.
    /// - Output: Update only the active history transaction or the existing idle observer.
    /// - What: Forward late height changes without replacing scroll callbacks.
    /// - Dependencies: PassiveInlineHistoryAnchorTransaction.
    func inlineViewportTransition(structuralStamp: StructuralStamp?,
                                  lazyPrepend: PassiveLazyPrependRuntime.Publication?) -> (() -> Void)? {
        if let page = inlineHistory.page(stamp: lazyPrepend?.stamp) {
            let tx = inlineHistory.transaction, id = page.id
            return { tx.layoutChanged(pageID: id) }
        }
        return passiveIdleViewportTransition(structuralStamp: structuralStamp, lazyPrepend: lazyPrepend)
    }

    var inlineHistoryOwnsPaging: Bool {
        guard let capture = inlineHistory.request?.capture, capture.nativeStamp == passiveLazyPrepend.registry.stamp,
              ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false) else { return false }
        switch inlineHistory.state.phase {
        case .complete, .idle: return false
        case .unavailable: return !inlineHistory.rows.isEmpty
        default: return true
        }
    }

    /// - Input: Wheel or settled native viewport.
    /// - Output: Whether this scene owns the paging decision.
    /// - What: Never start a competing raw prepend while a display page is pending.
    /// - Dependencies: Current lazy publication and existing window-specific scroll bridge.
    func requestInlineHistory(event: NSEvent?) -> Bool {
        guard inlineHistoryOwnsPaging, let capture = inlineHistory.request?.capture else { return false }
        if let event, event.scrollingDeltaY <= 0 || !chatScrollBridge.isEventOverChat(event) { return true }
        guard !isChatBottomVisible || event != nil else { return true }
        inlineHistory.requestPage(runtime: passiveLazyPrepend, ledger: passiveScrollRemountLedger,
                                  bridge: chatScrollBridge) {
            ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false)
        }
        return true
    }

    /// - Input: An explicit edit, retry, resend or rollback from this window's scoped notification.
    /// - Output: Permission to run the existing handler using only the ordinary store.
    /// - What: Only explicit operations may seek a saved row into canonical history. Rendering never does.
    /// - Dependencies: Normal modification checks and exact selected message identity.
    func admitInlineAction(_ id: String) -> Bool {
        guard !inlineHistory.rows.isEmpty, let capture = inlineHistory.request?.capture,
              inlineHistory.rows.contains(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return true }
        let chat = capture.scope.owner.chatID
        guard inlineHistory.page(stamp: capture.nativeStamp) != nil, appState.canModifyWorkspaceChat(chat),
              ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false) else { return false }
        return messageStore.loadOlderUntilContains(sessionId: chat, messageID: id)
            && messageStore.messages.contains(where: { $0.id.utf8.elementsEqual(id.utf8) })
    }

    /// - Input: Real scroll intent, possibly one of multiple wheel packets.
    /// - Output: A single native remeasurement after the gesture.
    /// - What: Inserting during a gesture invalidates the old anchor before SwiftUI
    ///   can mount its successor. Reserve only once, after the last packet.
    /// - Dependencies: Window-local bridge, matching raw stamp and native receipt.
    func scheduleResidentSettle(towardOlder: Bool?) {
        let runtime = passiveLazyStructural, bridge = chatScrollBridge
        guard let publication = runtime.acknowledged, runtime.window != nil else { return }
        runtime.settleTask?.cancel()
        runtime.settleTask = nil
        let version = bridge.userScrollInputVersion
        let direction = towardOlder ?? bridge.userScrollTowardTail.map { !$0 }
        let origin = bridge.userScrollOrigin
        guard version != 0 else { return }
        runtime.settleTask = Task { @MainActor in
            // Coalesce one actual input burst, including its trailing SwiftUI
            // settled callback. Downward/repeated input still measures idle,
            // but a same-version or non-older callback cannot reveal twice.
            do { try await Task.sleep(for: .milliseconds(370)) } catch { return }
            guard !Task.isCancelled, publication == runtime.acknowledged,
                  publication == runtime.desired, !runtime.isTransitionPending,
                  bridge.userScrollInputVersion == version, !bridge.isUserScrolling(),
                  lazyStructuralStillCurrent() else { return }
            runtime.settleTask = nil
            sampleLazyIdleViewport()
            #if DEBUG
            traceLazyVisit("settle")
            #endif
            let snapshot = bridge.currentSnapshot()
            guard snapshot.viewportHeight > 0, !ChatScrollLogic.isAtPhysicalBottom(offsetY: snapshot.offsetY,
                    maxOffsetY: snapshot.maxOffsetY, backingScale: bridge.scrollBackingScale),
                  snapshot.offsetY < snapshot.viewportHeight * ChatWindowLogic.prefetchScreens,
                  PassiveResidentOlderIntent.isOlder(explicit: direction, origin: origin,
                    current: snapshot, scale: bridge.scrollBackingScale),
                  runtime.window?.hasHiddenCanonicalRows == true || messageStore.hasMoreMessages,
                  runtime.olderIntent.claim(version: version, isOlder: true) else { return }
            if runtime.window?.hasHiddenCanonicalRows == true { _ = revealLazyStructuralOlderRows() }
            else { loadOlderPage() }
        }
    }

    #if DEBUG
    /// - Input: A local layout edge. - Output: Content-free diagnostic counters.
    /// - What: Distinguish a missing observation from a real bottom or active reader.
    /// - Dependencies: Exact native lease and local visit.
    func traceLazyVisit(_ event: String) {
        guard ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1" else { return }
        let runtime = passiveLazyStructural
        let sample = chatScrollBridge.currentSnapshot()
        let registry = passiveLazyPrepend.registry
        let anchor = registry.stamp.flatMap { registry.visibleAnchor(stamp: $0, ledger: passiveScrollRemountLedger) }
        let viewport = anchor.flatMap { passiveScrollRemountLedger.currentLazyViewport(lease: $0.lease) }
        let current = runtime.idleObservation.current
        let line = "[P01] \(event) raw=\(messageStore.messages.count) rows=\(runtime.desired?.displayedIDs.count ?? 0)"
            + " y=\(sample.offsetY)/\(sample.maxOffsetY) visible=\(viewport?.sample.isWindowVisibleOnScreen == true)"
            + " anchor=\(anchor != nil) seen=\(current?.encounteredGroups.count ?? -1)"
            + " old=\(current?.observedGroups.count ?? -1) eligible=\(current?.mayCheckDeadline == true)"
            + " ack=\(runtime.acknowledged?.displayedIDs.count ?? 0) reveal=\(runtime.reveal != nil)"
            + " issued=\(runtime.revealIssued) retained=\(runtime.revealCorrectionCancelled) trim=\(runtime.trimID != nil)"
            + " input=\(chatScrollBridge.userScrollInputVersion)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
    #endif
}
