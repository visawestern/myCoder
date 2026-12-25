import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

extension ChatPanelView {
    package typealias StructuralStamp = PassiveEagerRevealAnchorController.Stamp

    /// - Input: current passive capture from the same raw canonical feed.
    /// - Output: actual existing panel/window/chat/visit scope, or nil.
    /// - What: this is a view-visit fence, not a new operational session ID.
    /// - Dependencies: passive scene and existing visible hydration visit.
    package func structuralScope(capture: PassiveChatDisplayCapture) -> PassiveStructuralPanelRuntime.Scope? {
        guard let scene = passiveScrollSceneID, let chat = capture.chatID, !chat.isEmpty,
              messageStore.currentSessionID == chat else { return nil }
        let hydrationVisitID = messageStore.partsHydrationVisitID
        if let current = passiveStructuralRuntime.scope, current.owner.windowID == scene,
           current.owner.chatID == chat, current.projectRoot == capture.projectRoot,
           current.hydrationVisitID == hydrationVisitID { return current }
        return .init(owner: .init(windowID: scene, chatID: chat, displayGeneration: UUID()),
                     projectRoot: capture.projectRoot, hydrationVisitID: hydrationVisitID)
    }

    /// - Input: current canonical snapshot.
    /// - Output: an opt-in stamp for bounded eager rows only.
    /// - What: stop counting as soon as eleven user anchors are found; normal
    ///   short chats and long/lazy chats incur no additional SQL or frame keys.
    /// - Dependencies: existing stable eager-stack decision.
    private func structuralEligible(_ canonical: ChatFeedSnapshot) -> Bool {
        let runtime = passiveStructuralRuntime
        guard messageStore.visibleUsesEagerFeedStack, canonical.count <= 250,
              messageStore.messages.count <= 250 else { return false }
        if runtime.window == nil, runtime.expectedCorrection == nil, runtime.readTask == nil,
           runtime.attempted || runtime.interacted || appState.serverConnected || visibleSessionIsStreaming { return false }
        if runtime.window?.hasHiddenCanonicalRows == true { return true }
        guard messageStore.messages.first?.role == .user else { return false }
        return messageStore.messages.reversed().lazy.filter { $0.role == .user }.prefix(11).count == 11
    }

    /// - Input: the real canonical display from the existing MessageStore.
    /// - Output: visible passive snapshot and matching eager stamp.
    /// - What: retain the original data path when uncertain. A source/capture
    ///   mismatch exposes canonical rows instead of hiding unverified data.
    /// - Dependencies: PassiveChatPresentationWindow and the owner-local controller.
    package func structuralPresentation(
        canonical: ChatFeedSnapshot, capture: PassiveChatDisplayCapture
    ) -> (feed: ChatFeedSnapshot, stamp: StructuralStamp?) {
        let _ = passiveStructuralPublicationPulse
        let runtime = passiveStructuralRuntime
        let scope = structuralScope(capture: capture)
        runtime.enter(scope)
        noteFreshOrdinaryBody(canonical: canonical, scope: scope)
        guard let scope, structuralEligible(canonical) else {
            if runtime.desired != nil || runtime.window != nil || runtime.expectedCorrection != nil {
                runtime.anchor.invalidateFrames()
                runtime.discardPendingProjection()
            }
            return (canonical, nil)
        }
        let ids = canonical.messages.map(\.id)
        var resetFullRevision = false
        if let complete = runtime.window, !complete.hasHiddenCanonicalRows,
           complete.canonicalIDs != ids || runtime.installedSourceRevision != runtime.sourceRevision {
            runtime.anchor.cancel()
            runtime.discardPendingProjection()
        }
        if let window = runtime.window, window.hasHiddenCanonicalRows {
            // Active-phase protection may change without a MessageStore publisher
            // event. Read the small bounded set again instead of caching a true
            // result by the canonical source revision alone.
            let protected = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID)
            let rawIDs = Set(messageStore.messages.map(\.id))
            let validProtection = protected.map {
                $0.isSubset(of: rawIDs) && $0.isDisjoint(with: runtime.initiallyHiddenRawIDs)
            } == true
            if window.owner != scope.owner || window.canonicalIDs != ids || !validProtection
                || runtime.installedSourceRevision != runtime.sourceRevision {
                // Same-owner fail-open: attempt exact row-relative correction
                // from the still-published old native layout before exposing
                // newly unhidden canonical data. Never authorize a tail pin
                // from a remembered UI latch alone.
                runtime.anchor.cancel()
                let prior = runtime.published
                let oldAnchor = prior.flatMap {
                    runtime.anchor.visibleAnchor(stamp: $0.stamp, presentedIDs: $0.ids)
                }
                runtime.discardPendingProjection()
                resetFullRevision = true
                let stamp = StructuralStamp(owner: scope.owner, revision: runtime.revision,
                                            layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
                if let oldAnchor, ids.contains(oldAnchor.rowID),
                   runtime.anchor.arm(oldAnchor, newStamp: stamp, expectedPresentedIDs: ids,
                                      allowBottom: oldAnchor.isAtPhysicalBottom) {
                    runtime.expectCorrection(stamp)
                }
            }
        }
        let window = runtime.window
        let feed = window?.presentation(canonical: canonical, owner: scope.owner) ?? canonical
        let presented = feed.messages.map(\.id)
        if window == nil, runtime.desired?.ids != presented, !resetFullRevision {
            runtime.revision = UUID()
        }
        let stamp = StructuralStamp(owner: scope.owner, revision: window?.revision ?? runtime.revision,
                                    layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        if runtime.expectedCorrection == stamp, runtime.validatedCorrectionPublication != stamp {
            // This is the actual first SwiftUI publication of the changed
            // presented IDs, not merely the earlier admission callback.
            // A physical reader movement after arm but before this body must
            // veto a trim before the document can shrink and clamp to bottom.
            let wasIdleTrim = runtime.expectedIdleTrimStamp == stamp
            guard canPublishIdleTrim(stamp: stamp, presentedIDs: presented),
                  runtime.anchor.mayPublishArmed(newStamp: stamp, expectedPresentedIDs: presented) else {
                runtime.anchor.cancel()
                if let previous = runtime.cancelUnpublishedCorrection() {
                    if wasIdleTrim { DispatchQueue.main.async { sampleStructuralIdleViewport() } }
                    let priorFeed = previous.presentation(canonical: canonical, owner: scope.owner)
                    let priorStamp = StructuralStamp(owner: previous.owner, revision: previous.revision,
                                                     layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
                    runtime.desired = .init(stamp: priorStamp, ids: priorFeed.messages.map(\.id))
                    return (priorFeed, priorStamp)
                }
                return (canonical, nil)
            }
            runtime.validatedCorrectionPublication = stamp
            runtime.previousAcknowledgedWindow = nil
        }
        runtime.desired = .init(stamp: stamp, ids: presented)
        return (feed, stamp)
    }

    /// The SwiftUI preference callback can precede the AppKit marker's final
    /// layout. Defer one main-thread turn, discard every superseded packet
    /// including another packet with the very same stamp, then require the
    /// exact new content extent in the native controller.
    /// - Input: exact SwiftUI eager packet, stamp, IDs and current proxy.
    /// - Output: one deferred validation of latest packet.
    /// - What: wait one main turn for local AppKit marker layout; drop superseded callbacks.
    /// - Dependencies: runtime nonce and publishStructuralFrames.
    package func scheduleStructuralFrames(
        _ packets: [PassiveEagerAnchorFramePacket], stamp: StructuralStamp?,
        ids: [String], proxy: ScrollViewProxy
    ) {
        let runtime = passiveStructuralRuntime
        guard let stamp, runtime.desired?.stamp == stamp, runtime.desired?.ids == ids,
              stamp.layoutRevision == runtime.sourceRevision else { return }
        let submission = UUID()
        runtime.frameSubmissionID = submission
        DispatchQueue.main.async {
            guard runtime.frameSubmissionID == submission else { return }
            runtime.frameSubmissionID = nil
            publishStructuralFrames(packets, stamp: stamp, ids: ids, proxy: proxy)
        }
    }

    /// - Input: exact eager native frame packet of the actual published feed.
    /// - Output: no data mutation; optionally finishes one passive correction/read/navigation.
    /// - What: reject stale packets and await actual publication of a reveal
    ///   before invoking normal navigator/focus UI behavior.
    /// - Dependencies: PassiveEagerRevealAnchorController and existing proxy.
    package func publishStructuralFrames(
        _ packets: [PassiveEagerAnchorFramePacket], stamp: StructuralStamp?, ids: [String],
        proxy: ScrollViewProxy
    ) {
        let runtime = passiveStructuralRuntime
        guard let stamp, stamp.layoutRevision == runtime.sourceRevision,
              let desired = runtime.desired, desired.stamp == stamp, desired.ids == ids else { return }
        guard runtime.anchor.publishFrames(packets, stamp: stamp, presentedIDs: ids) else {
            if rejectUnacknowledgedFreshOpening(stamp: stamp) { return }
            if runtime.expectedCorrection == stamp || runtime.provisionalInitialTrim == stamp {
                restoreAfterFailedStructuralCorrection(publication: desired)
            }
            return
        }
        runtime.published = desired
        guard acknowledgeFreshInitialPublication(desired) else { return }
        // A shorter idle body is provisional until the current native
        // acknowledgement also proves the same prepared DB generation.
        let idleBridge: DatabaseBridge?
        if runtime.expectedIdleTrimStamp != nil {
            guard let bridge = messageStore.dbBridge as? DatabaseBridge,
                  bridge === appState.databaseBridge,
                  runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: bridge) else {
                restoreAfterFailedStructuralCorrection(publication: desired)
                return
            }
            idleBridge = bridge
        } else {
            idleBridge = nil
        }
        let correctionAccepted = runtime.anchor.completeIfPublished()
        if let idleBridge {
            guard messageStore.dbBridge === idleBridge, appState.databaseBridge === idleBridge,
                  runtime.canAcknowledgeIdleTrim(stamp: stamp, bridge: idleBridge) else {
                restoreAfterFailedStructuralCorrection(publication: desired)
                return
            }
        }
        if runtime.expectedCorrection == stamp || runtime.provisionalInitialTrim == stamp {
            if correctionAccepted {
                acceptStructuralCorrection(stamp: stamp, runtime: runtime)
            } else {
                // No accepted anchor correction means no authority to hide.
                // Expose canonical rows and, only with a fresh real reader
                // receipt, restore the prefix without a tail pin.
                restoreAfterFailedStructuralCorrection(publication: desired)
                return
            }
        }
        if let pending = runtime.pendingNavigation,
           structuralNavigationStillPublished(pending.authority) {
            runtime.pendingNavigation = nil
            runStructuralNavigation(pending, proxy: proxy)
        }
        if exposeUnscrollableStructuralPrefix(publication: desired) { return }
        sampleStructuralIdleViewport()
        startPassiveStructuralReadIfNeeded(publication: desired)
    }

    /// - Input: the exact native correction already acknowledged by the controller.
    /// - Output: cleared provisional state and optional exact detached row release.
    /// - What: consume the acknowledged correction once, with the original order.
    /// - Dependencies: local runtime and scoped idle pool release.
    private func acceptStructuralCorrection(stamp: StructuralStamp, runtime: PassiveStructuralPanelRuntime) {
        runtime.provisionalInitialTrim = nil
        runtime.expectedCorrection = nil
        runtime.validatedCorrectionPublication = nil
        runtime.previousAcknowledgedWindow = nil
        let wasIdleTrim = runtime.expectedIdleTrimStamp == stamp
        let idleRelease = runtime.pendingIdlePoolRelease
        runtime.expectedIdleTrimStamp = nil
        runtime.pendingIdlePoolRelease = nil
        if wasIdleTrim, let idleRelease, idleRelease.stamp == stamp {
            releaseAcknowledgedIdleRows(idleRelease)
        }
    }

    /// A provisional cut whose correction did not survive publication is
    /// not an accepted hidden window. If the new local viewport is away from
    /// bottom, attempt an exact fresh row-relative restoration; regardless of
    /// geometry, expose all canonical rows, never manufacture a tail pin.
    /// - Input: publication whose pending native correction failed.
    /// - Output: canonical rows exposed or already present.
    /// - What: fail open, use fresh away-reader anchor only when valid, never force a tail pin.
    /// - Dependencies: runtime correction authority and native controller.
    package func restoreAfterFailedStructuralCorrection(publication: PassiveStructuralPanelRuntime.Publication) {
        let runtime = passiveStructuralRuntime
        let canonicalIDs = runtime.window?.canonicalIDs ?? publication.ids
        runtime.anchor.cancel()
        // If all canonical rows are already present, no more mutations or
        // scroll commands are necessary. Never retry a failed correction loop.
        guard canonicalIDs != publication.ids else {
            runtime.expectedCorrection = nil
            runtime.validatedCorrectionPublication = nil
            runtime.previousAcknowledgedWindow = nil
            runtime.provisionalInitialTrim = nil
            runtime.expectedIdleTrimStamp = nil
            runtime.pendingIdlePoolRelease = nil
            return
        }
        let fresh = runtime.anchor.visibleAnchor(stamp: publication.stamp, presentedIDs: publication.ids)
        runtime.discardPendingProjection()
        if let scope = runtime.scope, let fresh, !fresh.isAtPhysicalBottom {
            let stamp = StructuralStamp(owner: scope.owner, revision: runtime.revision,
                                        layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
            if runtime.anchor.arm(fresh, newStamp: stamp, expectedPresentedIDs: canonicalIDs) {
                runtime.expectCorrection(stamp)
                runtime.desired = .init(stamp: stamp, ids: canonicalIDs)
            }
        }
        passiveStructuralPublicationPulse = UUID()
    }

    /// A viewport resize may leave the retained suffix too short to scroll.
    /// Re-expose the resident prefix while still at the actual native bottom,
    /// so the existing wheel/paging path can reach older canonical rows.
    /// - Input: current real mounted eager publication.
    /// - Output: whether an inaccessible resident prefix was made available.
    /// - What: if retained suffix fits viewport, reveal all earlier resident groups before wheel paging.
    /// - Dependencies: native bottom/scrollability and structural window plan.
    private func exposeUnscrollableStructuralPrefix(
        publication: PassiveStructuralPanelRuntime.Publication
    ) -> Bool {
        let runtime = passiveStructuralRuntime
        guard var window = runtime.window, window.hasHiddenCanonicalRows, let scope = runtime.scope,
              let local = runtime.anchor.visibleAnchor(stamp: publication.stamp, presentedIDs: publication.ids),
              !local.isScrollable, local.isAtPhysicalBottom,
              let plan = window.planOlderTurns(owner: window.owner, revision: window.revision,
                                               preserving: local.rowID, count: window.hiddenPrefixCount),
              window.commit(plan) else { return false }
        let stamp = StructuralStamp(owner: window.owner, revision: window.revision,
                                    layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        guard runtime.anchor.arm(local, newStamp: stamp, expectedPresentedIDs: window.presentedIDs,
                                 allowBottom: true) else { return false }
        let previouslyAcknowledged = runtime.window
        runtime.window = window
        runtime.expectCorrection(stamp, previousWindow: previouslyAcknowledged)
        passiveStructuralPublicationPulse = UUID()
        return true
    }

    /// - Input: real current eager publication.
    /// - Output: one read-only background SQLite request per eligible chat visit.
    /// - What: cheap user-anchor guard, exact full canonical-tail capture,
    ///   protection/read revision and current physical-bottom validation.
    /// - Dependencies: structural receipt, local native anchor, database bridge.
    private func startPassiveStructuralReadIfNeeded(publication: PassiveStructuralPanelRuntime.Publication) {
        let runtime = passiveStructuralRuntime
        guard runtime.window == nil, !runtime.attempted, !runtime.interacted,
              let scope = runtime.scope, publication.stamp.owner == scope.owner, canStartStructuralRead(scope: scope),
              let local = runtime.anchor.visibleAnchor(stamp: publication.stamp, presentedIDs: publication.ids),
              local.isAtPhysicalBottom, local.isScrollable,
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID) else { return }
        let raw = messageStore.messages
        let count = raw.lazy.filter { $0.role == .user }.count
        guard count > 10, raw.first?.role == .user else { return }
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let revision = runtime.sourceRevision
        guard canonical.messages.map(\.id) == publication.ids,
              let request = PassiveStructuralSpanReceipt.capture(
                raw: raw, displayed: canonical, owner: scope.owner, projectRoot: scope.projectRoot,
                revision: revision, protectedIDs: rawProtection.union(local.visibleIDs)) else { return }
        runtime.attempted = true
        let id = UUID()
        runtime.readID = id
        let bridge = appState.databaseBridge
        runtime.readTask = Task { @MainActor in
            defer {
                if runtime.readID == id {
                    runtime.readID = nil
                    runtime.readTask = nil
                }
            }
            let read = Task.detached(priority: .utility) { () -> LocalDisplayHistorySpan? in
                do {
                    return try bridge.db.readLocalDisplayHistorySpan(
                        sessionID: scope.owner.chatID, userAnchorCount: count)
                } catch {
                    return nil
                }
            }
            let span = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled, runtime.readID == id, let span else { return }
            admitPassiveStructuralRead(span, request: request, publication: publication,
                                       scope: scope, revision: revision, bridge: bridge)
        }
    }

    /// - Input: exact window/chat/root/visit scope.
    /// - Output: true only for a current local idle loaded tail.
    /// - What: cheap conservative precheck before native frame scan or SQL.
    /// - Dependencies: MessageStore read-only flags and existing scroll state.
    package func canStartStructuralRead(scope: PassiveStructuralPanelRuntime.Scope) -> Bool {
        messageStore.currentSessionID == scope.owner.chatID
            && messageStore.partsHydrationVisitID == scope.hydrationVisitID
            && appState.selectedSession?.id == scope.owner.chatID
            && appState.toolWorkingDirectory == scope.projectRoot
            && messageStore.loadedSessionID == scope.owner.chatID
            && messageStore.visibleWindowStart != nil && !messageStore.hasNewerMessages
            && !messageStore.isLoadingMessages && !messageStore.isPagingOlder && !messageStore.isLoadingOlder
            && !appState.serverConnected && !visibleSessionIsStreaming && !messageStore.hasUnsavedHistoryChanges
            && highlightedMessageID == nil && appState.messageFocusRequest == nil
            && isChatBottomVisible && !scrollTracking.releasedByLiveOffset
            && scrollTracking.pendingOpeningTail == nil && scrollTracking.pendingTailJump == nil
            && !scrollTracking.isFollowSuppressed()
    }

    /// - Input: exact request and result, current owner/geometry must still match.
    /// - Output: optional bounded eager cut in the passive feed only.
    /// - What: verify full current raw/displayed capture, protection and exact physical bottom before proposing trim.
    /// - Dependencies: typed span evidence and native correction controller.
    private func admitPassiveStructuralRead(
        _ span: LocalDisplayHistorySpan, request: PassiveStructuralSpanReceipt.Capture,
        publication: PassiveStructuralPanelRuntime.Publication, scope: PassiveStructuralPanelRuntime.Scope,
        revision: UUID, bridge: DatabaseBridge
    ) {
        let runtime = passiveStructuralRuntime
        guard runtime.scope == scope, runtime.sourceRevision == revision,
              runtime.published == publication, runtime.desired == publication,
              !runtime.interacted, appState.databaseBridge === bridge, canStartStructuralRead(scope: scope),
              let local = runtime.anchor.visibleAnchor(stamp: publication.stamp, presentedIDs: publication.ids),
              local.isAtPhysicalBottom, local.isScrollable,
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID) else { return }
        let raw = messageStore.messages
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        guard let current = PassiveStructuralSpanReceipt.capture(
            raw: raw, displayed: canonical, owner: scope.owner, projectRoot: scope.projectRoot,
            revision: revision, protectedIDs: rawProtection.union(local.visibleIDs)),
              let receipt = PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
                span: span, requested: request, current: current),
              !receipt.hiddenDisplayedIDs.isEmpty,
              let evidence = PassiveChatPresentationWindow.Evidence.validated(
                receipt: receipt, canonical: canonical, owner: scope.owner, projectRoot: scope.projectRoot,
                sourceRevision: revision,
                protectedDisplayIDs: rawProtection.intersection(receipt.canonicalDisplayedIDs).union(local.visibleIDs),
                confirmedBottom: true, searchingOrSeeking: false) else { return }
        let next = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        let stamp = StructuralStamp(owner: scope.owner, revision: next.revision,
                                    layoutRevision: revision, projectRoot: scope.projectRoot)
        // Keep an offscreen retained lead-in so this bounded eager cut can
        // still scroll upward before needing a resident reveal.
        guard next.hasHiddenCanonicalRows,
              let firstVisible = publication.ids.firstIndex(where: { local.visibleIDs.contains($0) }),
              firstVisible - next.hiddenPrefixCount >= 2,
              runtime.anchor.arm(local, newStamp: stamp, expectedPresentedIDs: next.presentedIDs,
                                 allowBottom: true) else { return }
        runtime.window = next
        runtime.installedSourceRevision = revision
        runtime.initiallyHiddenRawIDs = Set(receipt.hiddenRawIDs)
        runtime.initiallyHiddenDisplayIDs = receipt.hiddenDisplayedIDs
        runtime.provisionalInitialTrim = stamp
        runtime.expectCorrection(stamp)
        passiveStructuralPublicationPulse = UUID()
    }

    /// Initial SwiftUI tail settlement can move the clip without changing
    /// content-space row preferences. The existing scroll observer supplies a
    /// cheap wake only; exact owner-local native geometry still decides.
    /// - Input: existing scroll wake after tail geometry settles.
    /// - Output: optional initial bounded SQLite receipt request.
    /// - What: retry only unsettled eligibility before first read; never poll or issue more SQL for an admitted visit.
    /// - Dependencies: current exact publication and pending-tail tickets.
    package func retryPassiveStructuralAdmissionAtPhysicalBottom() {
        let runtime = passiveStructuralRuntime
        guard runtime.window == nil, !runtime.attempted, !runtime.interacted,
              runtime.readTask == nil, scrollTracking.pendingOpeningTail == nil, scrollTracking.pendingTailJump == nil,
              let published = runtime.published, runtime.desired == published else { return }
        startPassiveStructuralReadIfNeeded(publication: published)
    }

    package var hasStructuralResidentOlderRows: Bool {
        passiveStructuralRuntime.window?.hasHiddenCanonicalRows == true
    }

    /// - Input: an explicit request to browse older rows.
    /// - Output: true if resident prefix is handled (including retry when geometry is unsettled).
    /// - What: reveal whole groups with exact native local anchor, before the existing DB paging path.
    /// - Dependencies: structural window and owner-local native correction.
    package func revealStructuralOlderRows() -> Bool {
        let runtime = passiveStructuralRuntime
        guard var window = runtime.window, window.hasHiddenCanonicalRows else { return false }
        guard let published = runtime.published, let scope = runtime.scope,
              published.stamp.owner == window.owner, published.stamp.revision == window.revision,
              let local = runtime.anchor.visibleAnchor(stamp: published.stamp, presentedIDs: window.presentedIDs),
              !local.isAtPhysicalBottom,
              let plan = window.planOlderTurns(owner: window.owner, revision: window.revision,
                                               preserving: local.rowID, count: 1),
              window.commit(plan) else { return true }
        let stamp = StructuralStamp(owner: window.owner, revision: window.revision,
                                    layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
        guard runtime.anchor.arm(local, newStamp: stamp, expectedPresentedIDs: window.presentedIDs) else { return true }
        releaseTailFollow()
        let previouslyAcknowledged = runtime.window
        runtime.window = window
        runtime.expectCorrection(stamp, previousWindow: previouslyAcknowledged)
        passiveStructuralPublicationPulse = UUID()
        return true
    }

    /// - Input: an explicit user navigation/focus request for a potentially hidden resident row.
    /// - Output: true when ordinary navigation must wait for exact reveal publication.
    /// - What: no model action is changed; the original UI callback runs only on matching eager IDs.
    /// - Dependencies: structural window and exact interaction ticket.
    package func requestStructuralNavigation(
        targetID: String, intent: PassiveStructuralPanelRuntime.NavigationIntent, proxy: ScrollViewProxy
    ) -> Bool {
        let runtime = passiveStructuralRuntime
        guard var window = runtime.window, window.canonicalIDs.contains(targetID) else { return false }
        // Explicit selection no longer preserves the prior reading anchor.
        // Both already-presented and newly revealed targets receive a
        // publication and interaction ticket before calling a proxy.
        if !window.presentedIDs.contains(targetID) {
            guard case .reveal(let plan) = window.planExplicitTarget(
                targetID, owner: window.owner, revision: window.revision), window.commit(plan) else { return true }
            releaseTailFollow()
            runtime.anchor.cancel()
            runtime.window = window
            passiveStructuralPublicationPulse = UUID()
        }
        guard let ticket = window.navigationTicket(targetID: targetID) else { return true }
        let pending = PassiveStructuralPanelRuntime.PendingNavigation(
            authority: .init(ticket: ticket, interactionID: runtime.interactionID), intent: intent)
        if structuralNavigationStillPublished(pending.authority) {
            runStructuralNavigation(pending, proxy: proxy)
        } else {
            runtime.pendingNavigation = pending
        }
        return true
    }

    /// - Input: exact pending UI intent and live proxy.
    /// - Output: original requested view navigation or no-op.
    /// - What: revalidate current publication/interaction before applying any proxy action.
    /// - Dependencies: navigator, focus and bridge UI callbacks.
    private func runStructuralNavigation(_ pending: PassiveStructuralPanelRuntime.PendingNavigation,
                                         proxy: ScrollViewProxy) {
        guard structuralNavigationStillPublished(pending.authority) else { return }
        let targetID = pending.authority.ticket.targetID
        switch pending.intent {
        case .navigator:
            revealNavigatorMessage(targetID, proxy: proxy, presentationTicket: pending.authority)
        case .focus(let requestID):
            guard let request = appState.messageFocusRequest, request.id == requestID,
                  request.messageID == targetID else { return }
            revealFocusedMessage(request, proxy: proxy, presentationTicket: pending.authority)
        case .bridge(let anchor):
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(targetID, anchor: anchor) }
        }
    }

    /// - Input: optional structural navigation authority.
    /// - Output: true for ordinary path or exact current structural ticket.
    /// - What: reject stale delayed proxy callbacks on user input, scope, source or publication change.
    /// - Dependencies: runtime interaction and native published IDs.
    package func structuralNavigationStillPublished(
        _ authority: PassiveStructuralPanelRuntime.NavigationAuthority?
    ) -> Bool {
        guard let authority else { return true }
        let runtime = passiveStructuralRuntime
        guard let state = runtime.window, let published = runtime.published,
              runtime.interactionID == authority.interactionID else { return false }
        return published.stamp.layoutRevision == runtime.sourceRevision
            && state.mayNavigate(authority.ticket, publishedOwner: published.stamp.owner,
                                 publishedRevision: published.stamp.revision, publishedIDs: published.ids)
    }

    /// Explicit canonical seek to an unloaded target may use the existing
    /// active store paging path; reveal all previously hidden resident rows.
    /// - Input: explicit target outside the resident window.
    /// - Output: all canonical resident rows available to existing seek.
    /// - What: clear only passive filtering before existing unmodified canonical history load.
    /// - Dependencies: runtime projection and existing seek path.
    package func exposeStructuralRowsForCanonicalSeek() {
        let runtime = passiveStructuralRuntime
        guard runtime.window?.hasHiddenCanonicalRows == true else { return }
        runtime.anchor.cancel()
        runtime.discardPendingProjection()
        passiveStructuralPublicationPulse = UUID()
    }

    /// - Input: actual local reader/nav event or cautious live signal.
    /// - Output: old passive authority canceled; pulse only for pending layout.
    /// - What: cancel deferred read, native correction and stale navigation without a scroll command.
    /// - Dependencies: runtime owner and interaction receipts.
    package func notePassiveStructuralInteraction(notifyOrdinary: Bool = true) {
        if notifyOrdinary {
            passiveOrdinaryPrepend.noteInteraction()
            passiveLazyPrepend.noteInteraction()
        }
        let runtime = passiveStructuralRuntime
        guard runtime.scope != nil else { return }
        runtime.lastObservedBridgeInput = ChatScrollBridge.shared.lastUserScrollAt
        runtime.observedLiveScroll = ChatScrollBridge.shared.isLiveScrolling
        let transitionPending = runtime.provisionalInitialTrim != nil || runtime.expectedCorrection != nil
            || runtime.freshInitialStamp != nil
        if !runtime.interacted || runtime.window != nil || transitionPending || runtime.pendingNavigation != nil {
            runtime.noteInteraction()
        }
        if transitionPending { passiveStructuralPublicationPulse = UUID() }
        if runtime.window != nil, !runtime.initiallyHiddenDisplayIDs.isEmpty {
            runtime.anchor.requestViewportInputSettle()
        }
    }

    /// Existing native live-scroll signal is used only as a conservative
    /// cancellation fence, never for trim/anchor authority. A timestamp or
    /// start-of-live-scroll transition is counted once (not every geometry tick).
    /// - Input: existing native scroll snapshot wake.
    /// - Output: new input recognized once, or no-op.
    /// - What: bridge signal may cancel but never authorizes geometry, trim or native movement.
    /// - Dependencies: existing bridge live phase/timestamp and passive cancellation.
    package func observeStructuralBridgeInput() {
        let runtime = passiveStructuralRuntime
        guard runtime.scope != nil, runtime.window != nil || runtime.expectedCorrection != nil
                || runtime.pendingNavigation != nil || runtime.readTask != nil else { return }
        let bridge = ChatScrollBridge.shared
        let newInput = bridge.isUserScrolling() && bridge.lastUserScrollAt != nil
            && bridge.lastUserScrollAt != runtime.lastObservedBridgeInput
        let liveStarted = bridge.isLiveScrolling && !runtime.observedLiveScroll
        runtime.lastObservedBridgeInput = bridge.lastUserScrollAt
        runtime.observedLiveScroll = bridge.isLiveScrolling
        if newInput || liveStarted { notePassiveStructuralInteraction() }
    }
}
