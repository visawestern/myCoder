import Foundation
import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Initial trim may perform a corrective pin. Idle re-hide never does: only
/// its own current native bottom, actual visible rows and elapsed ticket apply.
@MainActor
enum PassiveStructuralReadViewport {
    case initialTrim(isFollowing: Bool, releasedByLiveOffset: Bool)
    case idleRehide(PassiveLazyIdleEncounterTracker.Observation)

    var mayRead: Bool {
        switch self {
        case .initialTrim(let isFollowing, let released):
            return isFollowing && !released
        case .idleRehide(let observation):
            return observation.mayCheckDeadline
        }
    }
}

/// Scene-local lazy idle scheduling and bounded passive re-hide preparation.
/// No cache release, canonical data mutation or operational chat action.
extension ChatPanelView {
    /// - Input: current actual positive lazy encounter from this scene.
    /// - Output: exact bound local source and its current saved route/visit.
    /// - What: no fallback to a global database, guessed directory or active
    ///   tool route. Caller must also refresh actual native/store protections.
    /// - Dependencies: scene history presentation owner and exact current scope.
    private func lazyIdleSource(for observation: PassiveLazyIdleEncounterTracker.Observation,
                                requireCurrentObservation: Bool = true)
        -> (source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope)? {
        let runtime = passiveLazyStructural
        guard (!requireCurrentObservation || runtime.idleObservation.current == observation),
              observation.mayCheckDeadline,
              let candidate = runtime.candidate, candidate.scope.owner == observation.visit.display.owner,
              candidate.scope.owner.chatID.utf8.elementsEqual(observation.visit.display.owner.chatID.utf8),
              candidate.scope.projectRoot.utf8.elementsEqual(observation.visit.display.projectRoot.utf8),
              candidate.scope.hydrationVisitID == observation.visit.hydrationVisitID,
              candidate.sourceRevision == observation.visit.display.sourceRevision,
              passiveScrollSceneID == candidate.scope.owner.windowID, !appState.isLoading,
              let bridge = candidate.bridge, bridge === appState.databaseBridge, messageStore.dbBridge === bridge,
              observation.visit.database.matches(bridge),
              let selected = appState.selectedSession,
              selected.id.utf8.elementsEqual(candidate.scope.owner.chatID.utf8),
              let workspace = appState.selectedWorkspace,
              workspace.path.utf8.elementsEqual(candidate.scope.projectRoot.utf8),
              appState.toolWorkingDirectory.utf8.elementsEqual(candidate.scope.projectRoot.utf8),
              let source = workspacePassiveVisualHistory?.source(sceneID: candidate.scope.owner.windowID,
                                                                  bridge: bridge) else { return nil }
        let scope = PassiveVisualHistoryScope(owner: candidate.scope.owner, projectRoot: workspace.path,
            sessionDirectory: selected.directory, hydrationVisitID: candidate.scope.hydrationVisitID,
            sourceRevision: candidate.sourceRevision)
        guard let identity = observation.visit.sourceIdentity, identity.scope == scope,
              identity.sourceObjectID == ObjectIdentifier(source),
              identity.backendScope == appState.workspaceSceneBackendSelection.scope,
              identity.backendVisit == appState.workspaceSceneBackendVisit else { return nil }
        return (source, scope)
    }

    /// - Input: native observer's refreshed actual same-scene observation.
    /// - Output: one detached metadata-only source proof before any 300s timer.
    /// - What: ordinary/offscreen/stale state does not arm; an unchanged
    ///   candidate doesn't reread. The actual native observer stays event-driven.
    /// - Dependencies: source exact owner/write epoch and local deadline state.
    func reconcileLazyIdleDeadline() {
        let runtime = passiveLazyStructural, state = passiveLazyStructural.idleDeadline
        guard let observation = runtime.idleObservation.current,
              let current = lazyIdleSource(for: observation) else {
            state.invalidate()
            return
        }
        guard let request = state.prepare(observation: observation, source: current.source,
                                          scope: current.scope) else { return }
        let source = request.source, scope = request.scope
        state.preparationTask = Task { @MainActor in
            let read = Task.detached(priority: .utility) { () -> PassiveVisualHistorySource.Opening? in
                guard !Task.isCancelled else { return nil }
                do { return try source.open(scope: scope) }
                catch { return nil } // unreadable local metadata cannot authorize a deadline
            }
            let opening = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            defer { state.finishPreparation(id: request.id) }
            guard !Task.isCancelled, state.request?.id == request.id, let opening else { return }
            refreshLazyIdleObservation()
            guard let refreshed = runtime.idleObservation.current,
                  let exact = lazyIdleSource(for: refreshed),
                  exact.source === source, exact.scope == scope,
                  let ticket = state.arm(request, opening: opening, current: refreshed,
                                         now: ContinuousClock().now) else { return }
            #if DEBUG
            beginLazyIdleEvidence(deadline: ticket.due)
            #endif
            state.schedule(ticket, signal: $passiveLazyIdleWakeID)
        }
    }

    /// - Input: one existing scene-local monotonic deadline wake ID.
    /// - Output: at most one verified current metadata claim and fresh full-span read.
    /// - What: independently refresh actual positive native/store/protection
    ///   and source epoch; no direct scroll, release or raw mutation.
    /// - Dependencies: exact pending deadline, current bound source and actual viewport.
    package func handleLazyIdleWake(_ wakeID: UUID) {
        let runtime = passiveLazyStructural, state = passiveLazyStructural.idleDeadline
        guard let armed = state.armed, armed.ticket.id == wakeID else { return }
        noteLazyIdleProgress("wake", due: armed.ticket.due)
        refreshLazyIdleObservation()
        let current = runtime.idleObservation.current
        let exact = current.flatMap { lazyIdleSource(for: $0) }
        guard let verified = state.verify(wakeID: wakeID, current: current, source: exact?.source,
                         scope: exact?.scope, now: ContinuousClock().now) else {
            noteLazyIdleProgress(current == armed.request.observation ? "verify-denied" : "viewport-changed",
                                 due: armed.ticket.due)
            return
        }
        noteLazyIdleProgress("verified", due: armed.ticket.due)
        guard let capture = captureLazyIdleRehide(verified) else {
            state.invalidate()
            return
        }
        readLazyIdleRehideSpan(verified: verified, capture: capture)
    }

    /// - Input: anonymous outcome for one already identified deadline.
    /// - Output: an optional debug QA counters-only sample.
    /// - What: an old read may not log for another scene or ticket.
    /// - Dependencies: the existing opt-in evidence and original due instant.
    private func noteLazyIdleProgress(_ phase: String, due: ContinuousClock.Instant) {
        #if DEBUG
        passiveLazyPrepend.registry.ownedText.evidence?.sample(phase, matchingDeadline: due)
        #endif
    }

    private struct IdleRehideCapture {
        let canonical: ChatFeedSnapshot
        let raw: PassiveStructuralSpanReceipt.Capture
        let protectedDisplayIDs: Set<String>
        let observation: PassiveLazyIdleEncounterTracker.Observation
        let bridge: DatabaseBridge
    }

    /// - Input: verified old claim and current ordinary owner/native/store facts.
    /// - Output: bounded same-source capture for the fresh full-span comparison.
    /// - What: no read on changed source, input, active data or protected/visible prefix.
    /// - Dependencies: exact old viewport and existing raw protection API.
    private func captureLazyIdleRehide(_ verified: PassiveLazyIdleDeadlineState.Verified) -> IdleRehideCapture? {
        let runtime = passiveLazyStructural, armed = verified.armed
        guard runtime.hasRevealedIdleRows, runtime.idleDeadline.verified?.armed.ticket == armed.ticket,
              let observation = runtime.idleObservation.current, observation == armed.request.observation,
              PassiveStructuralReadViewport.idleRehide(observation).mayRead else {
            noteLazyIdleProgress("capture-viewport-denied", due: armed.ticket.due)
            return nil
        }
        guard let exact = lazyIdleSource(for: observation),
              exact.source === armed.request.source, exact.scope == armed.request.scope, verified.sourceIsCurrent else {
            noteLazyIdleProgress("capture-source-denied", due: armed.ticket.due)
            return nil
        }
        guard lazyIdleReaderIsReady, let scope = passiveStructuralRuntime.scope, canReadStructuralScope(scope: scope),
              let candidate = runtime.candidate, let bridge = candidate.bridge, let publication = runtime.acknowledged,
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID) else {
            noteLazyIdleProgress("capture-reader-denied", due: armed.ticket.due)
            return nil
        }
        let raw = messageStore.messages, canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let visible = Set(publication.displayedIDs.filter { observation.viewport.observedVisibleIDs.contains(Data($0.utf8)) })
        guard raw.count <= 60, !raw.isEmpty, visible.count == observation.viewport.observedVisibleIDs.count,
              PassiveLazyStructuralPanelRuntime.exact(raw.map(\.id), candidate.rawIDs),
              PassiveLazyStructuralPanelRuntime.exact(canonical.messages.map(\.id), candidate.window.canonicalIDs),
              rawProtection.isDisjoint(with: candidate.hiddenRawIDs),
              rawProtection.isSubset(of: Set(candidate.rawIDs)) else {
            noteLazyIdleProgress("capture-raw-protection-denied", due: armed.ticket.due)
            return nil
        }
        var remaining = 524_288
        for message in raw {
            for length in [message.id.utf8.count, message.content.utf8.count, message.reasoning.utf8.count] {
                guard length <= remaining else {
                    noteLazyIdleProgress("capture-budget-denied", due: armed.ticket.due)
                    return nil
                }
                remaining -= length
            }
        }
        guard let capture = PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical,
            owner: scope.owner, projectRoot: scope.projectRoot, revision: candidate.sourceRevision,
            protectedIDs: rawProtection.union(visible)) else {
            noteLazyIdleProgress("capture-span-denied", due: armed.ticket.due)
            return nil
        }
        return IdleRehideCapture(canonical: canonical, raw: capture,
            protectedDisplayIDs: rawProtection.intersection(canonical.messages.map(\.id)).union(visible),
            observation: observation, bridge: bridge)
    }

    /// - Input: exact once-only claim and bounded captured local data.
    /// - Output: one cancellable current full-tail read; stale results are ignored.
    /// - What: unchanged deadline cannot relaunch; no file or active history store changes.
    /// - Dependencies: existing read-only SQLite tail-span API and deadline cancellation.
    private func readLazyIdleRehideSpan(verified: PassiveLazyIdleDeadlineState.Verified,
                                        capture: IdleRehideCapture) {
        let state = passiveLazyStructural.idleDeadline, armed = verified.armed
        let bridge = capture.bridge, generation = capture.observation.visit.database.generation
        let chatID = armed.request.scope.owner.chatID
        guard state.preparationTask == nil else {
            noteLazyIdleProgress("read-busy", due: armed.ticket.due)
            return
        }
        state.preparationTask = Task { @MainActor in
            defer { state.finishPreparation(id: armed.request.id) }
            let read = Task.detached(priority: .utility) { () -> LocalDisplayHistorySpan? in
                guard !Task.isCancelled else { return nil }
                do { return try bridge.db.readBoundedLocalDisplayTail(sessionID: chatID, expectedGeneration: generation) }
                catch { return nil }
            }
            let span = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled, let span else {
                noteLazyIdleProgress(Task.isCancelled ? "read-cancelled" : "read-unavailable", due: armed.ticket.due)
                return
            }
            noteLazyIdleProgress("span-read", due: armed.ticket.due)
            admitLazyIdleRehideSpan(span, verified: verified, requested: capture)
        }
    }

    /// - Input: fresh full stored tail and original verified request.
    /// - Output: one narrower, provisional scene-local native reservation.
    /// - What: data, protection, source epoch and real native viewport must
    ///   still match. No corrective scroll or actual cache release.
    /// - Dependencies: exact full-span receipt and passive trim controller.
    private func admitLazyIdleRehideSpan(_ span: LocalDisplayHistorySpan,
        verified: PassiveLazyIdleDeadlineState.Verified, requested: IdleRehideCapture) {
        refreshLazyIdleObservation()
        let runtime = passiveLazyStructural, due = verified.armed.ticket.due
        guard let current = captureLazyIdleRehide(verified), current.bridge === requested.bridge,
              let receipt = PassiveStructuralSpanReceipt.validateCanonicalTailSpan(span: span,
                    requested: requested.raw, current: current.raw) else {
            noteLazyIdleProgress("span-denied", due: due)
            return
        }
        guard let baseline = runtime.candidate?.window, let previous = runtime.window,
              let evidence = PassiveChatPresentationWindow.Evidence.validated(receipt: receipt,
                    canonical: current.canonical, owner: current.raw.owner, projectRoot: current.raw.projectRoot,
                    sourceRevision: current.raw.revision, protectedDisplayIDs: current.protectedDisplayIDs,
                    confirmedBottom: true, searchingOrSeeking: false),
              let target = PassiveLazyIdleRehideHandoff.candidate(canonical: current.canonical, evidence: evidence,
                    previous: previous, baseline: baseline, verified: verified, current: current.observation) else {
            noteLazyIdleProgress("candidate-denied", due: due)
            return
        }
        guard let id = runtime.beginIdleRehide(target: target, verified: verified, native: passiveLazyPrepend,
                    ledger: passiveScrollRemountLedger) else {
            noteLazyIdleProgress("reservation-denied", due: due)
            return
        }
        noteLazyIdleProgress("reserved", due: due)
        runtime.timeout?.cancel()
        runtime.timeout = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard runtime.idleRehide?.reservationID == id else { return }
            noteLazyIdleProgress("reservation-timeout", due: due)
            if runtime.cancelUnissuedIdleRehide(native: passiveLazyPrepend) {
                passiveStructuralPublicationPulse = UUID()
            } else {
                discardLazyStructuralProjection()
            }
        }
        passiveStructuralPublicationPulse = UUID()
    }

    private var lazyIdleReaderIsReady: Bool {
        guard let scope = passiveStructuralRuntime.scope else { return false }
        return !appState.environment.isBusyInAnotherWindow(scope.owner.chatID)
            && highlightedMessageID == nil && appState.messageFocusRequest == nil
            && messageText.isEmpty && attachmentStore.attachedFiles.isEmpty
            && attachmentStore.attachedImages.isEmpty && focusLoadingTask == nil && queuedEditSessionID == nil
            && scrollTracking.pendingOpeningTail == nil && scrollTracking.pendingTailJump == nil
    }

    /// - Input: independent handoff after deadline retirement and current scene.
    /// - Output: true only for the same live source bound to the selected owner.
    /// - What: a new prospective body cannot inherit a previous DB/write epoch.
    /// - Dependencies: exact source instance, binding and prepared generation.
    func lazyIdleRehideStillCurrent(_ handoff: PassiveLazyIdleRehideHandoff) -> Bool {
        let armed = handoff.verified.armed
        guard lazyIdleReaderIsReady,
              let exact = lazyIdleSource(for: armed.request.observation, requireCurrentObservation: false),
              exact.source === armed.request.source, exact.scope == armed.request.scope else { return false }
        return handoff.sourceIsCurrent
    }
}
