import SwiftUI
import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage

/// Optional same-read resident lazy UI projection. Keep canonical history,
/// active operations, stock paging and explicit navigation in their old paths.
extension ChatPanelView {
    /// - Input: current actual canonical feed and exact ordinary owner.
    /// - Output: the same canonical feed or an authorized resident structural suffix.
    /// - What: actual first body stays full; provisional trim/reveal revalidate before issuing IDs.
    /// - Dependencies: read-only candidate, native reservation and current DB/source.
    package func lazyStructuralFeed(canonical: ChatFeedSnapshot,
                                   scope: PassiveStructuralPanelRuntime.Scope?) -> ChatFeedSnapshot {
        let runtime = passiveLazyStructural
        guard let candidate = runtime.candidate else { return canonical }
        guard let scope, lazyStructuralFacts(candidate, canonical: canonical, scope: scope) else {
            runtime.discard(native: passiveLazyPrepend)
            return canonical
        }
        guard runtime.window != nil else { return canonical }
        guard runtime.idleRehide.map({ lazyIdleRehideStillCurrent($0) }) != false,
              runtime.prepareBody(native: passiveLazyPrepend, ledger: passiveScrollRemountLedger) else {
            if (runtime.cancelUnissuedIdleRehide(native: passiveLazyPrepend)
                || runtime.cancelUnissuedReveal(native: passiveLazyPrepend)), let previous = runtime.window {
                return previous.presentation(canonical: canonical, owner: scope.owner)
            }
            runtime.discard(native: passiveLazyPrepend)
            return canonical
        }
        return runtime.window?.presentation(canonical: canonical, owner: scope.owner) ?? canonical
    }

    /// - Input: exact same-read metadata and current canonical/display owner.
    /// - Output: current local proof still matches, not a viewport claim.
    /// - What: every publisher/owner/protected/bridge/generation mismatch fails open.
    /// - Dependencies: existing read-only MessageStore/AppState flags.
    private func lazyStructuralFacts(_ candidate: PassiveLazyStructuralPanelRuntime.Candidate,
                                     canonical: ChatFeedSnapshot, scope: PassiveStructuralPanelRuntime.Scope) -> Bool {
        guard !messageStore.visibleUsesEagerFeedStack, candidate.scope.owner == scope.owner,
              candidate.scope.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              candidate.scope.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              candidate.scope.hydrationVisitID == scope.hydrationVisitID,
              candidate.sourceRevision == passiveStructuralRuntime.sourceRevision,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.loadedSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              let bridge = candidate.bridge, messageStore.dbBridge === bridge,
              appState.databaseBridge === bridge, bridge.db.startupReadReceipt == candidate.generation,
              messageStore.visibleWindowStart != nil, !messageStore.hasNewerMessages,
              !messageStore.isLoadingMessages, !messageStore.isPagingOlder, !messageStore.isLoadingOlder,
              !appState.serverConnected, !visibleSessionIsStreaming, !messageStore.hasUnsavedHistoryChanges,
              PassiveLazyStructuralPanelRuntime.exact(candidate.rawIDs, messageStore.messages.map(\.id)),
              PassiveLazyStructuralPanelRuntime.exact(candidate.window.canonicalIDs, canonical.messages.map(\.id)),
              let protected = messageStore.passiveStructuralProtectedHistoryIDs(sessionID: scope.owner.chatID,
                                                                                visitID: scope.hydrationVisitID),
              protected.allSatisfy({ id in candidate.rawIDs.contains { $0.utf8.elementsEqual(id.utf8) } }),
              protected.allSatisfy({ id in !candidate.hiddenRawIDs.contains { $0.utf8.elementsEqual(id.utf8) } }) else { return false }
        return true
    }

    /// - Input: current candidate and actual source/owner; - Output: fresh bounded live facts.
    /// - What: callbacks never infer proof from a previous body. - Dependencies: exact canonical snapshot.
    func lazyStructuralStillCurrent() -> Bool {
        guard let candidate = passiveLazyStructural.candidate, let scope = passiveStructuralRuntime.scope else { return false }
        return lazyStructuralFacts(candidate, canonical: ChatFeedRenderLogic.snapshot(from: messageStore.messages), scope: scope)
    }

    /// - Input: actual current lazy scene's native geometry transition.
    /// - Output: a fresh positive idle encounter observation or no authority.
    /// - What: only a real acknowledged partial resident reveal participates;
    ///   existing current store/owner/protection facts and visible native
    ///   intersections are mandatory. No timer, cache release or scroll.
    /// - Dependencies: same-read lazy candidate and local native registry.
    package func sampleLazyIdleViewport() {
        refreshLazyIdleObservation()
        reconcileLazyIdleDeadline()
    }

    /// - Input: current actual lazy scene state.
    /// - Output: current positive observation, independent of a scheduled wake.
    /// - What: the wake can refresh native/store facts without rearming itself.
    /// - Dependencies: exact current partial resident presentation.
    func refreshLazyIdleObservation() {
        let runtime = passiveLazyStructural
        guard runtime.mayObserveIdleGeometry else {
            runtime.idleObservation.invalidate()
            runtime.idleDeadline.invalidate()
            return
        }
        guard runtime.hasRevealedIdleRows else {
            runtime.idleObservation.clearCurrent()
            runtime.idleDeadline.invalidate()
            return
        }
        guard lazyStructuralStillCurrent() else {
            runtime.idleObservation.invalidate()
            runtime.idleDeadline.invalidate()
            return
        }
        runtime.observeIdleViewport(native: passiveLazyPrepend, ledger: passiveScrollRemountLedger)
    }

    /// - Input: actual mounted eager or lazy publication.
    /// - Output: its own optional native viewport callback.
    /// - What: ordinary lazy bodies never scan for idle encounters; only
    ///   the exact prospective revealed body installs only the signal; the
    ///   receiver still requires actual acknowledgement.
    /// - Dependencies: existing eager callback and exact lazy scene state.
    func passiveIdleViewportTransition(structuralStamp: StructuralStamp?,
                                       lazyPrepend: PassiveLazyPrependRuntime.Publication?) -> (() -> Void)? {
        if structuralStamp != nil { return { sampleStructuralIdleViewport() } }
        let runtime = passiveLazyStructural
        guard let lazyPrepend, runtime.mayObserveIdleGeometry,
              lazyPrepend.structuralRevision == runtime.window?.revision,
              lazyPrepend.scope == runtime.candidate?.scope else { return nil }
        return { sampleLazyIdleViewport() }
    }

    /// - Input: genuine existing user-driven scroll settle in the actual mounted body.
    /// - Output: its same local idle sample; ordinary navigation remains unchanged.
    /// - What: no synthetic layout wake or new paging behavior.
    /// - Dependencies: existing eager sample and ordinary latest-ten route.
    func notePassiveIdleScrollSettled(structuralStamp: StructuralStamp?) {
        if structuralStamp != nil { sampleStructuralIdleViewport() }
        else {
            if passiveLazyStructural.window != nil {
                scheduleResidentSettle(towardOlder: true)
            } else {
                _ = requestOrdinaryLatestTenPage()
            }
            sampleLazyIdleViewport()
        }
    }

    /// - Input: current actual lazy marker publication (canonical or projected).
    /// - Output: same owner's pending publication; no immediate scroll command.
    /// - What: attach only the exact live candidate's displayed IDs.
    /// - Dependencies: ordinary lazy runtime and current source/owner.
    package func recordLazyStructuralPublication(_ publication: PassiveLazyPrependRuntime.Publication?) {
        let runtime = passiveLazyStructural
        if !runtime.recordPublication(publication), runtime.hasState || runtime.hasPendingRead {
            runtime.discard(native: passiveLazyPrepend)
        }
    }

    /// - Input: native marker/scroll wake from the same local lazy feed.
    /// - Output: optional one provisional trim only after real bottom and retained lead-in.
    /// - What: no first-frame guess; one actual same-read resident candidate is eligible.
    /// - Dependencies: exact old physical last and topmost visible row, bounded trim controller.
    package func retryLazyStructuralTrimAtBottom() {
        let runtime = passiveLazyStructural
        if runtime.candidate == nil {
            if let publication = runtime.desired { startPostSettleLazyStructuralReadIfNeeded(publication: publication) }
            return
        }
        guard !passiveStructuralRuntime.interacted, let scope = passiveStructuralRuntime.scope,
              canStartStructuralRead(scope: scope), lazyStructuralStillCurrent(),
              let id = runtime.beginTrim(native: passiveLazyPrepend, ledger: passiveScrollRemountLedger) else { return }
        runtime.timeout?.cancel()
        runtime.timeout = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard runtime.trimID == id else { return }
            discardLazyStructuralProjection()
        }
        passiveStructuralPublicationPulse = UUID()
    }

    /// - Input: actual UI body/marker callback and the local ScrollViewReader proxy.
    /// - Output: one bounded native acknowledgement or original explicit navigation.
    /// - What: no per-scroll row scan; current-stamp observation exists only for a candidate/trim/seek.
    /// - Dependencies: exact native marker registry and current owner/source.
    package func observeLazyStructuralPublication(_ publication: PassiveLazyPrependRuntime.Publication,
                                                  proxy: ScrollViewProxy) {
        let runtime = passiveLazyStructural
        guard runtime.desired == publication else { return }
        if runtime.candidate == nil {
            guard canObservePostSettleLazyStructural(publication: publication) else { return }
            if runtime.observedStamp != publication.stamp {
                runtime.clearObservation(native: passiveLazyPrepend)
                runtime.observedStamp = publication.stamp
                runtime.observation = passiveLazyPrepend.registry.observeCurrentBody(stamp: publication.stamp) {
                    guard runtime.desired == publication, runtime.candidate == nil else { return }
                    startPostSettleLazyStructuralReadIfNeeded(publication: publication)
                    if runtime.postReadAttemptScope == publication.scope { runtime.clearObservation(native: passiveLazyPrepend) }
                }
            }
            DispatchQueue.main.async {
                guard runtime.desired == publication, runtime.candidate == nil else { return }
                startPostSettleLazyStructuralReadIfNeeded(publication: publication)
                if runtime.postReadAttemptScope == publication.scope { runtime.clearObservation(native: passiveLazyPrepend) }
            }
            return
        }
        let awaitsNavigation = runtime.navigation != nil && runtime.navigation?.published == nil
        let awaitsInitial = runtime.window == nil && runtime.navigation == nil
        guard runtime.reveal == nil, runtime.trimID != nil || awaitsNavigation || awaitsInitial else { return }
        if runtime.observedStamp != publication.stamp {
            runtime.clearObservation(native: passiveLazyPrepend)
            runtime.observedStamp = publication.stamp
            if runtime.navigation != nil || runtime.idleRehide != nil {
                runtime.observation = passiveLazyPrepend.registry.observeCurrentBody(stamp: publication.stamp) {
                    acknowledgeLazyStructuralPublication(publication, proxy: proxy)
                }
            } else if let last = publication.displayedIDs.last {
                runtime.observation = passiveLazyPrepend.registry.observe(stamp: publication.stamp, rowID: last) {
                    acknowledgeLazyStructuralPublication(publication, proxy: proxy)
                }
            }
        }
        // Preference/representable layout may arrive after body evaluation; the
        // exact registry callback above may deliver one later real receipt.
        DispatchQueue.main.async { acknowledgeLazyStructuralPublication(publication, proxy: proxy) }
    }

    /// - Input: actual local marker receipt; - Output: confirm provisional trim or source-bound full seek body.
    /// - What: reject stale callbacks; never authorize a tail pin from a remembered latch.
    /// - Dependencies: exact current source/owner/bridge and native trim/registry.
    private func acknowledgeLazyStructuralPublication(_ publication: PassiveLazyPrependRuntime.Publication,
                                                       proxy: ScrollViewProxy) {
        let runtime = passiveLazyStructural
        guard runtime.desired == publication, runtime.hasState else { return }
        guard lazyStructuralStillCurrent(),
              runtime.idleRehide.map({ lazyIdleRehideStillCurrent($0) }) != false else {
            discardLazyStructuralProjection()
            return
        }
        if runtime.navigation != nil {
            guard let pending = runtime.acknowledgeNavigation(publication: publication,
                native: passiveLazyPrepend, ledger: passiveScrollRemountLedger) else { return }
            runStructuralNavigation(pending, proxy: proxy)
        } else if runtime.trimID != nil, runtime.trimIssued, let window = runtime.window,
                  publication.structuralRevision == window.revision {
            switch runtime.acknowledgeTrim(publication: publication, native: passiveLazyPrepend,
                                           ledger: passiveScrollRemountLedger) {
            case .awaitingMarker: return
            case .confirmed:
                if runtime.acknowledgedIdleRelease != nil {
                    releaseAcknowledgedLazyIdleRows()
                    sampleLazyIdleViewport()
                }
            case .rejected: discardLazyStructuralProjection()
            }
        } else if runtime.window == nil { retryLazyStructuralTrimAtBottom() }
    }

    /// - Input: explicit older scroll request. - Output: handled resident prefix or original DB paging fallback.
    /// - What: only same-source typed reverse reveal; no new canonical data operation.
    /// - Dependencies: real retained native away marker and exact committed window.
    package func revealLazyStructuralOlderRows() -> Bool {
        let runtime = passiveLazyStructural
        guard let window = runtime.window, window.hasHiddenCanonicalRows else { return false }
        if runtime.isTransitionPending { return true }
        guard lazyStructuralStillCurrent(), runtime.acknowledged == runtime.desired else {
            discardLazyStructuralProjection()
            return true
        }
        guard runtime.beginReveal(native: passiveLazyPrepend, onCompletion: { id, accepted in
            guard runtime.reveal?.requestID == id else { return }
            #if DEBUG
            traceLazyVisit(accepted ? "reveal-accepted" : "reveal-rejected")
            #endif
            guard lazyStructuralStillCurrent(), runtime.finishReveal(id: id, accepted: accepted) else {
                discardLazyStructuralProjection()
                return
            }
            // An eleventh request can be the final hidden resident group.
            // Keep its typed publication while the standard older pager remains available.
            sampleLazyIdleViewport()
        }) else {
            // A transient lack of markers is not permission to expose the entire resident tail.
            // Leave the current document in place and retry only on a new navigation edge.
            #if DEBUG
            traceLazyVisit("reveal-unavailable")
            #endif
            return true
        }
        releaseTailFollow()
        passiveStructuralPublicationPulse = UUID()
        return true
    }

    /// - Input: original explicit target/intent. - Output: pending full canonical body or ordinary route.
    /// - What: keep active seek semantics; no new active navigation or scroll implementation.
    /// - Dependencies: exact resident IDs and native publication acknowledgement.
    package func requestLazyStructuralNavigation(targetID: String, intent: PassiveStructuralPanelRuntime.NavigationIntent,
                                                proxy: ScrollViewProxy) -> Bool {
        let runtime = passiveLazyStructural
        guard let window = runtime.window, window.hasHiddenCanonicalRows,
              window.canonicalIDs.contains(where: { $0.utf8.elementsEqual(targetID.utf8) }) else { return false }
        guard lazyStructuralStillCurrent() else {
            discardLazyStructuralProjection()
            return false
        }
        guard let navigation = runtime.beginNavigation(targetID: targetID, intent: intent,
            interactionID: passiveStructuralRuntime.interactionID, native: passiveLazyPrepend) else { return false }
        let ticket = navigation.pending.authority.ticket
        runtime.timeout = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard runtime.navigation?.pending.authority.ticket == ticket, runtime.navigation?.published == nil else { return }
            discardLazyStructuralProjection()
        }
        passiveStructuralPublicationPulse = UUID()
        // A provisional trim canceled before its first body can leave the
        // exact full canonical body already mounted. Acknowledge its real
        // current marker immediately; otherwise await the changed body normally.
        if let publication = runtime.desired, publication.structuralRevision == nil,
           PassiveLazyStructuralPanelRuntime.exact(publication.displayedIDs, navigation.fullWindow.canonicalIDs) {
            observeLazyStructuralPublication(publication, proxy: proxy)
        }
        return true
    }

    /// - Input: original exact delayed navigation authority. - Output: current same native full publication or false.
    /// - What: stale owner/source/query/interaction callbacks cannot scroll a later chat.
    /// - Dependencies: typed navigation ticket and actual local native publication.
    package func lazyStructuralNavigationStillPublished(_ authority: PassiveStructuralPanelRuntime.NavigationAuthority) -> Bool {
        guard passiveLazyStructural.navigationStillPublished(authority, interactionID: passiveStructuralRuntime.interactionID) else { return false }
        return lazyStructuralStillCurrent()
    }

    /// - Input: actual local input. - Output: revoke candidate/provisional work, retain acknowledged reader's suffix.
    /// - What: one pixel cannot cause deferred trim/anchor motion. - Dependencies: current local pending IDs.
    package func noteLazyStructuralInteraction(navigationTargetID: String? = nil) {
        let runtime = passiveLazyStructural
        runtime.settleTask?.cancel()
        runtime.settleTask = nil
        runtime.noteIdleInput()
        guard runtime.hasState || runtime.hasPendingRead else { return }
        if runtime.cancelUnissuedIdleRehide(native: passiveLazyPrepend) {
            passiveStructuralPublicationPulse = UUID()
        }
        if let target = navigationTargetID, let window = runtime.window,
           window.canonicalIDs.contains(where: { $0.utf8.elementsEqual(target.utf8) }) {
            // This same call stack next requests explicit navigation. Keep only
            // the typed window for full-body acknowledgement; revoke every
            // provisional scroll authority before the requested target handoff.
            if let trimID = runtime.trimID { runtime.trim.cancel(id: trimID) }
            if let reveal = runtime.reveal { passiveLazyPrepend.cancelResidentReveal(requestID: reveal.requestID) }
            runtime.clearObservation(native: passiveLazyPrepend)
            runtime.timeout?.cancel()
            runtime.timeout = nil
            runtime.trimID = nil
            runtime.trimIssued = false
            runtime.idleRehide = nil
            runtime.reveal = nil
            runtime.revealIssued = false
            runtime.previousRevealWindow = nil
            runtime.navigation = nil
            return
        }
        if runtime.reveal != nil, !runtime.revealIssued, lazyStructuralStillCurrent(),
           runtime.cancelUnissuedReveal(native: passiveLazyPrepend) {
            passiveStructuralPublicationPulse = UUID()
            return
        }
        if runtime.window == nil || runtime.isTransitionPending || runtime.navigation != nil { discardLazyStructuralProjection() }
    }

    /// - Input: existing local AppKit event before normal delivery to this exact native window.
    /// - Output: synchronously cancel only this candidate/provisional correction; return event unchanged to caller.
    /// - What: independent of global bridge selection, including scrollbar mouse down and key/wheel before native motion.
    /// - Dependencies: exact live local remount lease/window/document, no event logging or new monitoring.
    package func noteExactLazyStructuralInput(_ event: NSEvent) {
        let runtime = passiveLazyStructural
        guard let scroll = runtime.localInputScroll(currentScope: passiveStructuralRuntime.scope,
            currentChatID: messageStore.currentSessionID, currentRoot: appState.toolWorkingDirectory,
            currentVisit: messageStore.partsHydrationVisitID, ledger: passiveScrollRemountLedger,
            eventWindow: event.window) else { return }
        if event.type == .keyDown || scroll.bounds.contains(scroll.convert(event.locationInWindow, from: nil)) {
            if runtime.hasState || runtime.hasPendingRead {
                noteLazyStructuralInteraction()
            } else {
                runtime.clearObservation(native: passiveLazyPrepend)
                passiveStructuralRuntime.noteInteraction()
            }
        }
    }

    /// - Input: current optional passive runtime. - Output: original canonical feed restored.
    /// - What: no force scroll, no source or model action. - Dependencies: local runtime and UI pulse.
    package func discardLazyStructuralProjection() {
        guard passiveLazyStructural.hasState || passiveLazyStructural.hasPendingRead else { return }
        passiveLazyStructural.discard(native: passiveLazyPrepend)
        passiveStructuralPublicationPulse = UUID()
    }
}
