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
                await inlineHistory.prepare(.init(holder: holder, capture: capture, includePreviewText: false),
                    backend: inlineEarlierCacheBackend(capture)) {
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
                noteInlineEarlierCache(publication: publication)
            }
            .onChange(of: inlineHistory.earlierCache.wakeID) { _, next in
                guard let next, let context = inlineEarlierCacheContext(publication: publication),
                      let page = inlineHistory.page(stamp: publication?.stamp),
                      let receipt = inlineHistory.earlierCache.take(wake: next, page: page, context: context)
                      else { return }
                releaseInlineEarlierDetachedCaches(receipt)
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
            return {
                tx.layoutChanged(pageID: id)
                noteInlineEarlierCache(publication: lazyPrepend)
            }
        }
        return passiveIdleViewportTransition(structuralStamp: structuralStamp, lazyPrepend: lazyPrepend)
    }

    /// - Input: exact current ordinary saved display, including active backend visit.
    /// - Output: no authority for a changed project/chat or protected local action.
    /// - What: A→B→A, re-linking, input or active history cannot reuse an old idle ticket.
    /// - Dependencies: byte-exact A01 scope, existing canonical protection and source.
    private func inlineEarlierCacheIsCurrent(_ capture: PassiveOrdinaryLatestTenNavigation.Capture,
                                              backend: PassiveInlineEarlierCacheRuntime.Backend) -> Bool {
        appState.workspaceSceneBackendSelection.scope == backend.scope
            && appState.workspaceSceneBackendVisit == backend.visit
            && ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false)
            && !appState.environment.isBusyInAnotherWindow(capture.scope.owner.chatID)
            && highlightedMessageID == nil && appState.messageFocusRequest == nil
            && messageText.isEmpty && attachmentStore.attachedFiles.isEmpty && attachmentStore.attachedImages.isEmpty
            && focusLoadingTask == nil && queuedEditSessionID == nil
            && scrollTracking.pendingOpeningTail == nil && scrollTracking.pendingTailJump == nil
    }

    /// - Input: the actual saved display capture and current backend selection.
    /// - Output: exact project/chat backend visit, or nil on mismatch.
    /// - What: same textual IDs never substitute for a different ownership epoch.
    /// - Dependencies: byte-exact paths and scene backend visit.
    private func inlineEarlierCacheBackend(_ capture: PassiveOrdinaryLatestTenNavigation.Capture)
        -> PassiveInlineEarlierCacheRuntime.Backend? {
        let scope = appState.workspaceSceneBackendSelection.scope
        guard scope.projectID?.isEmpty == false,
              scope.projectPath?.utf8.elementsEqual(capture.scope.projectRoot.utf8) == true,
              scope.chatID?.utf8.elementsEqual(capture.scope.owner.chatID.utf8) == true,
              scope.chatDirectory?.utf8.elementsEqual(capture.scope.sessionDirectory.utf8) == true else { return nil }
        return .init(scope: scope, visit: appState.workspaceSceneBackendVisit)
    }

    /// - Input: the current ordinary native publication, if mounted.
    /// - Output: a source-bound derivative-cache observation context, or nil.
    /// - What: this context alone does not authorize cache release or geometry.
    /// - Dependencies: frozen metadata visit, source/bridge and A01 owner.
    private func inlineEarlierCacheContext(publication: PassiveLazyPrependRuntime.Publication?)
        -> PassiveInlineEarlierCacheRuntime.Context? {
        guard let capture = inlineHistory.request?.capture,
              let backend = inlineEarlierCacheBackend(capture) else { return nil }
        return inlineHistory.earlierCacheContext(publication: publication, runtime: passiveLazyPrepend,
            ledger: passiveScrollRemountLedger, bridge: chatScrollBridge, backend: backend) {
                inlineEarlierCacheIsCurrent(capture, backend: backend)
            }
    }

    /// - Input: genuine current native viewport transition or settled scroll.
    /// - Output: positive earlier-group encounter or monotonic stationary countdown.
    /// - What: no publication, no scroll correction, no source read or active action.
    /// - Dependencies: exact current bound page and local native attachment.
    func noteInlineEarlierCache(publication: PassiveLazyPrependRuntime.Publication?) {
        guard let context = inlineEarlierCacheContext(publication: publication),
              let page = inlineHistory.page(stamp: publication?.stamp) else {
            inlineHistory.earlierCache.resetVisit()
            return
        }
        inlineHistory.earlierCache.observe(page: page, context: context)
    }

    /// - Input: actual local keyboard/mouse/wheel event before ordinary delivery.
    /// - Output: revoke only the locally bound earlier-cache timer/late native receipt.
    /// - What: never move or change any row.
    /// - Dependencies: exact local native window, document and scope.
    func noteInlineEarlierCacheInput(_ event: NSEvent) {
        guard let capture = inlineHistory.request?.capture, capture.nativeStamp == passiveLazyPrepend.registry.stamp,
              capture.scope.owner.windowID == passiveScrollSceneID,
              let lease = passiveScrollRemountLedger.activeLease,
              let scroll = passiveScrollRemountLedger.currentLazyNativeScroll(lease: lease),
              scroll.window === event.window else { return }
        if event.type == .keyDown || scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
            inlineHistory.earlierCache.noteInput()
        }
    }

    /// - Input: exact elapsed earlier groups and current stationary native bottom.
    /// - Output: only genuine already-detached scoped native and derived cache entries.
    /// - What: never change the page, decoded Messages, row layout, history or
    ///   cursor. A still-live native sibling remains untouched. No corrective scroll.
    /// - Dependencies: exact earlier typed selection and actual representable returns.
    private func releaseInlineEarlierDetachedCaches(_ receipt: PassiveInlineEarlierCacheRuntime.Receipt) {
        let owner = receipt.scope.owner, targets = Set(receipt.targetIDs)
        guard targets.count == receipt.targetIDs.count,
              let pool = passiveStructuralUIServices?.textViewPool,
              let authorization = passiveStructuralPoolAuthorization, authorization.ownerID == owner.windowID,
              authorization.isAuthorized(for: pool),
              let scene = workspaceRenderedRows, scene.ownerID == owner.windowID,
              messageStore.renderedRows === scene.store else { return }
        let expires = ContinuousClock.now + .seconds(4)
        let subscription = inlineHistory.earlierCache.returns
        /// - Input: the exact consumed elapsed receipt and current scoped pool.
        /// - Output: whether this still-current late-return subscription may stay.
        /// - What: release only actually detached, authorized derivative entries.
        /// - Dependencies: native use veto, exact source, owner and genuine pool returns.
        @MainActor func releaseIfCurrent() -> Bool {
            guard ContinuousClock.now < expires, authorization.isAuthorized(for: pool),
                  inlineHistory.earlierCache.stillOwns(receipt),
                  let page = inlineHistory.page(stamp: receipt.context.publication.stamp),
                  page.id == receipt.pageID, page.scope == receipt.scope, page.previewStamp == receipt.previewStamp,
                  let scroll = receipt.context.ledger.currentLazyNativeScroll(lease: receipt.bottom.receipt.lease)
                  else { return false }
            let detachedIDs = receipt.context.preview.inlineText.permittedIdleDetachedCacheIDs(page: page,
                targetIDs: receipt.targetIDs, scroll: scroll)
            let selected = Set(detachedIDs)
            guard !selected.isEmpty, selected.count == detachedIDs.count,
                  selected.isSubset(of: targets) else { return true }
            let detached = pool.releaseDetachedRows(display: owner, authorizedMessageIDs: selected,
                returnedAtOrBefore: ContinuousClock.now, authorization: authorization,
                requireMatchingSceneLease: true, requireRepresentableReturn: true)
            let derived = scene.releaseDetachedRows(detached, expectedOwner: owner, pool: pool,
                authorization: authorization, requireNoLiveTextSibling: true)
            _ = derived
            #if DEBUG
            if ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1" {
                let text = "[P01 inline detached] target=\(targets.count) eligible=\(selected.count) decoded=\(inlineHistory.rows.count) native=\(detached.releasedViewCount) derived=\(derived)\n"
                FileHandle.standardError.write(Data(text.utf8))
            }
            #endif
            return true
        }
        subscription.cancel()
        guard let id = pool.observeScopedDetachedReturns(display: owner, authorizedMessageIDs: targets,
            authorization: authorization, expiresAt: expires, onReturn: { _ in
                if !releaseIfCurrent() { subscription.cancel() }
            }) else { return }
        subscription.install(pool: pool, ownerID: owner.windowID, observationID: id)
        if !releaseIfCurrent() { subscription.cancel() }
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
        inlineHistory.earlierCache.noteInput()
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
        guard let publication = runtime.acknowledged, runtime.window != nil,
              let mount = scrollTracking.readingMount,
              let document = bridge.readingDocument(owner: scrollTracking, mountID: mount) else { return }
        runtime.settleTask?.cancel()
        runtime.settleTask = nil
        let version = bridge.userScrollInputVersion
        guard version != 0 else { return }
        // The raw older-page route owns its explicit wheel/key direction.
        // A phase-only callback can preserve it for this version, but an
        // unknown new version must prove actual same-extent upward motion.
        let direction = runtime.olderIntent.resolveDirection(version: version, explicit: towardOlder)
        let origin = bridge.userScrollOrigin
        runtime.settleTask = Task { @MainActor in
            // Coalesce one actual input burst, including its trailing SwiftUI
            // settled callback. Downward/repeated input still measures idle,
            // but a same-version or non-older callback cannot reveal twice.
            do { try await Task.sleep(for: .milliseconds(370)) } catch { return }
            guard !Task.isCancelled, publication == runtime.acknowledged,
                  publication == runtime.desired, !runtime.isTransitionPending,
                  bridge.userScrollInputVersion == version, !bridge.isUserScrolling(),
                  scrollTracking.readingMount == mount,
                  bridge.readingDocument(owner: scrollTracking, mountID: mount) == document,
                  lazyStructuralStillCurrent() else { return }
            runtime.settleTask = nil
            sampleLazyIdleViewport()
            #if DEBUG
            traceLazyVisit("settle")
            #endif
            let snapshot = bridge.currentSnapshot()
            #if DEBUG
            if ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1" {
                let resolved = direction.map { $0 ? "older" : "newer" } ?? "unknown"
                let starting = origin.map { "\($0.offsetY)/\($0.maxOffsetY)" } ?? "none"
                let line = "[P01 resident-direction] input=\(version) direction=\(resolved)"
                    + " origin=\(starting) actual=\(snapshot.offsetY)/\(snapshot.maxOffsetY)\n"
                FileHandle.standardError.write(Data(line.utf8))
            }
            #endif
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
