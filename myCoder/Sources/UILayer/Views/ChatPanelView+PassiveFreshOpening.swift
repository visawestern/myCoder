import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Fresh local first-view admission has no prior native viewport. Its
/// authority is the one real opening and identical lite data already read by
/// the canonical loader. No additional SQL and no active state mutation.
extension ChatPanelView {
    /// - Input: actual local opening identity and hydration visit before binding.
    /// - Output: optional one-shot same-read intent for the existing loader.
    /// - What: only a newly bound blank local feed with no prior body or
    ///   interaction may request a witness; no native-bottom inference.
    /// - Dependencies: current selected chat and PassiveFreshOpeningIntent.
    package func beginPassiveFreshOpening(sessionID: String, openingID: UUID,
                                          previousVisitID: UUID) -> PassiveStructuralPanelRuntime.FreshReadRequest? {
        let runtime = passiveStructuralRuntime
        guard messageStore.openingHistoryID == openingID,
              messageStore.loadingSessionID == sessionID,
              messageStore.currentSessionID?.utf8.elementsEqual(sessionID.utf8) == true,
              appState.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true,
              let bridge = messageStore.dbBridge as? DatabaseBridge,
              bridge === appState.databaseBridge else { return nil }
        let capture = PassiveChatDisplayCapture(chatID: sessionID, projectRoot: appState.toolWorkingDirectory)
        guard let scope = structuralScope(capture: capture) else { return nil }
        runtime.enter(scope)
        let intentScope = PassiveFreshOpeningIntent.Scope(owner: scope.owner, projectRoot: scope.projectRoot,
                                                          hydrationVisitID: scope.hydrationVisitID,
                                                          openingID: openingID)
        var intent = PassiveFreshOpeningIntent()
        let conditions = freshOpeningConditions(sessionID: sessionID,
                                                 hasCachedOrMergedRows: !messageStore.messages.isEmpty)
        guard intent.begin(scope: intentScope, previousVisitID: previousVisitID, conditions: conditions) else {
            return nil
        }
        return .init(intent: intent, scope: intentScope, bridge: bridge)
    }

    /// - Input: optional exact cold-local request and the existing loader's completed read.
    /// - Output: bounded witness retained until the first actual nonempty body.
    /// - What: caller verified live ownership before its normal defer and
    ///   completed the existing marker cleanup; record that exact current
    ///   source revision once. Any later publisher invalidates this intent.
    /// - Dependencies: same opening/visit, existing finishOpeningHistory.
    package func completePassiveFreshOpening(_ request: PassiveStructuralPanelRuntime.FreshReadRequest,
                                              result: PassiveLocalOpeningReadResult) {
        let runtime = passiveStructuralRuntime
        let expected = request.scope
        guard messageStore.openingHistoryID == nil, messageStore.loadingSessionID == nil,
              result.request.openingID == expected.openingID,
              result.request.hydrationVisitID == expected.hydrationVisitID,
              result.request.sessionID.utf8.elementsEqual(expected.owner.chatID.utf8),
              messageStore.hasCompletedPassiveLocalHistory(sessionID: expected.owner.chatID,
                                                           visitID: expected.hydrationVisitID),
              messageStore.currentSessionID?.utf8.elementsEqual(expected.owner.chatID.utf8) == true,
              messageStore.partsHydrationVisitID == expected.hydrationVisitID,
              appState.selectedSession?.id.utf8.elementsEqual(expected.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(expected.projectRoot.utf8),
              runtime.scope?.owner == expected.owner, runtime.scope?.hydrationVisitID == expected.hydrationVisitID,
              messageStore.dbBridge === request.bridge, appState.databaseBridge === request.bridge,
              result.totalMessageCount <= 250 || result.isBoundedLazyOpening, result.read.witness != nil,
              freshOpeningConditions(sessionID: expected.owner.chatID,
                                     hasCachedOrMergedRows: false).permitsFreshOpening else { return }
        _ = runtime.acceptCompletedFreshRead(request, result: result)
    }

    /// - Input: current canonical ordinary-body snapshot and exact owner.
    /// - Output: at most one pre-first-body suffix admission.
    /// - What: mark the first nonempty publication even when proof is absent
    ///   or rejected; a later body cannot call itself a fresh initial view.
    /// - Dependencies: current runtime scope and one-shot proof.
    package func noteFreshOrdinaryBody(canonical: ChatFeedSnapshot,
                                       scope: PassiveStructuralPanelRuntime.Scope?) {
        let runtime = passiveStructuralRuntime
        guard canonical.count > 0, let scope, !runtime.hasPublishedNonemptyBody else { return }
        if runtime.completedFreshRead != nil {
            admitFreshOpeningBeforeBody(canonical: canonical, scope: scope)
        } else {
            admitReturningLazyTail(canonical: canonical, scope: scope)
        }
        runtime.noteFreshNonemptyPublication()
    }

    /// - Input: a nonempty body evaluated outside the ordinary chat branch.
    /// - Output: no deferred first-view permission survives a nonordinary screen.
    /// - What: a later browser/center remount is not the same cold opening.
    /// - Dependencies: current passive owner and runtime visit.
    package func noteFreshBodyWithoutOrdinaryFeed(canonical: ChatFeedSnapshot,
                                                  capture: PassiveChatDisplayCapture) {
        guard canonical.count > 0, let scope = structuralScope(capture: capture) else { return }
        passiveStructuralRuntime.enter(scope)
        passiveStructuralRuntime.noteFreshNonemptyPublication()
    }

    /// - Input: actual first ordinary nonempty body, exact current raw data and completed opening witness.
    /// - Output: initial structural display window without physical-bottom claim.
    /// - What: consume the witness once; same exact local read, opening,
    ///   source/parts/DB generation and protected-free canonical data must
    ///   still match the exact completed source revision; even later same-byte
    ///   or navigator-only publisher events invalidate the proof.
    /// - Dependencies: PassiveFreshOpeningIntent and fresh typed evidence.
    private func admitFreshOpeningBeforeBody(canonical: ChatFeedSnapshot,
                                             scope: PassiveStructuralPanelRuntime.Scope) {
        let runtime = passiveStructuralRuntime
        guard var completed = runtime.completedFreshRead else { return }
        runtime.cancelFreshOpening()
        let expected = completed.request.scope
        let current = PassiveFreshOpeningIntent.Scope(owner: scope.owner, projectRoot: scope.projectRoot,
                                                       hydrationVisitID: scope.hydrationVisitID,
                                                       openingID: expected.openingID)
        guard PassiveFreshOpeningIntent.sameScope(expected, current),
              messageStore.openingHistoryID == nil || messageStore.openingHistoryID == expected.openingID,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.hasCompletedPassiveLocalHistory(sessionID: scope.owner.chatID,
                                                           visitID: scope.hydrationVisitID),
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              !messageStore.isLoadingMessages,
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              appState.databaseBridge === completed.request.bridge,
              messageStore.dbBridge === completed.request.bridge,
              canonical.count <= 250, messageStore.messages.count <= 250,
              let generation = completed.request.bridge.db.startupReadReceipt,
              let protected = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID), protected.isEmpty else { return }
        let raw = messageStore.messages
        let conditions = freshOpeningConditions(sessionID: scope.owner.chatID, hasCachedOrMergedRows: false)
        let eager = messageStore.visibleUsesEagerFeedStack
        let admission: PassiveFreshOpeningIntent.Proof?
        if eager {
            guard completed.result.totalMessageCount <= 250 else { return }
            admission = completed.request.intent.consume(
                scope: current, sourceRevision: runtime.sourceRevision, conditions: conditions, eager: true,
                databaseGeneration: generation, read: completed.result.read, raw: raw, canonical: canonical,
                protectedRawIDs: protected)
        } else {
            admission = completed.request.intent.consumeLazy(
                scope: current, sourceRevision: runtime.sourceRevision, conditions: conditions,
                databaseGeneration: generation, result: completed.result, currentEpoch: messageStore.passiveOpeningStorageEpoch,
                raw: raw, canonical: canonical, protectedRawIDs: protected)
        }
        guard let proof = admission, let evidence = PassiveChatPresentationWindow.Evidence.validatedFreshOpening(
                proof: proof, canonical: canonical, scope: current, sourceRevision: runtime.sourceRevision,
                databaseGeneration: generation) else { return }
        let candidate = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        guard candidate.hasHiddenCanonicalRows else { return }
        if !eager {
            passiveLazyStructural.installFresh(candidate, proof: proof, rawIDs: raw.map(\.id),
                                               bridge: completed.request.bridge, generation: generation)
            return
        }
        runtime.window = candidate
        runtime.installedSourceRevision = runtime.sourceRevision
        runtime.initiallyHiddenRawIDs = Set(proof.coverage.hiddenRawIDs)
        runtime.initiallyHiddenDisplayIDs = proof.coverage.hiddenDisplayedIDs
        runtime.attempted = true
        // No prior viewport or anchor is fabricated. A first native layout
        // must acknowledge this exact stamp, or the passive view fails open.
        runtime.freshInitialStamp = StructuralStamp(owner: scope.owner, revision: candidate.revision,
            layoutRevision: runtime.sourceRevision, projectRoot: scope.projectRoot)
    }

    /// - Input: current scene and first nonempty body of a cached selection.
    /// - Output: the verified newest ten turns for that visit, or the normal feed.
    /// - What: install after the store's selection notifications, before any row is mounted.
    /// - Dependencies: scoped returning visit and exact stored tail.
    private func admitReturningLazyTail(canonical: ChatFeedSnapshot, scope: PassiveStructuralPanelRuntime.Scope) {
        let runtime = passiveStructuralRuntime
        guard let requested = runtime.returningTail else { return }
        runtime.returningTail = nil
        let sessionID = scope.owner.chatID
        guard requested.request.hydrationVisitID == scope.hydrationVisitID, !appState.serverConnected,
              messageStore.visibleTotalMessageCount > 250, !messageStore.visibleUsesEagerFeedStack,
              appState.selectedSession?.id.utf8.elementsEqual(sessionID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              let generation = bridge.db.startupReadReceipt else { return }
        let visit = PassiveFreshOpeningIntent.Scope(owner: scope.owner, projectRoot: scope.projectRoot,
            hydrationVisitID: scope.hydrationVisitID, openingID: requested.request.openingID)
        let conditions = freshOpeningConditions(sessionID: sessionID, hasCachedOrMergedRows: true)
        guard let proof = messageStore.verifiedReturningTail(requested, scope: visit, revision: runtime.sourceRevision,
            conditions: conditions, bridge: bridge),
              let evidence = PassiveChatPresentationWindow.Evidence.validatedFreshOpening(proof: proof,
                canonical: canonical, scope: visit, sourceRevision: runtime.sourceRevision,
                databaseGeneration: generation) else { return }
        let candidate = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        guard candidate.hasHiddenCanonicalRows else { return }
        if passiveLazyStructural.candidate?.scope.hydrationVisitID != scope.hydrationVisitID {
            passiveLazyStructural.discard(native: passiveLazyPrepend)
        }
        passiveLazyStructural.installFresh(candidate, proof: proof, rawIDs: messageStore.messages.map(\.id),
                                           bridge: bridge, generation: generation, returning: true)
    }

    /// - Input: exact opening chat and whether its rows were cached or merged.
    /// - Output: conservative fresh-opening facts, not a bottom claim.
    /// - What: pending nav/focus, composer interaction, live/unsaved rows
    ///   and a previously published body all negate first-frame optimization.
    /// - Dependencies: read-only panel and existing MessageStore state.
    private func freshOpeningConditions(sessionID: String, hasCachedOrMergedRows: Bool)
        -> PassiveFreshOpeningIntent.Conditions {
        let runtime = passiveStructuralRuntime
        return .init(isLocal: !SessionHistorySourceLogic.asksServer(
            sessionID: sessionID, serverConnected: appState.serverConnected),
            hasCachedOrMergedRows: hasCachedOrMergedRows,
            hasPublishedNonemptyBody: runtime.hasPublishedNonemptyBody,
            hasInteraction: runtime.interacted || !messageText.isEmpty || !attachmentStore.attachedFiles.isEmpty
                || !attachmentStore.attachedImages.isEmpty,
            hasFocusOrSeek: appState.messageFocusRequest != nil || focusLoadingTask != nil
                || highlightedMessageID != nil || queuedEditSessionID != nil || messageStore.hasNewerMessages
                || messageStore.isPagingOlder || messageStore.isLoadingOlder,
            hasLiveOrUnsavedRows: visibleSessionIsStreaming || messageStore.streamingSessionIDs.contains(sessionID)
                || messageStore.hasUnsavedHistoryChanges || appState.isLoading)
    }

    /// - Input: exact first native frame publication proposed by a fresh opening.
    /// - Output: whether the actual native viewport confirms the latest visible row at its physical bottom.
    /// - What: fresh intent never proves bottom; away/unknown first geometry
    ///   exposes canonical rows, retaining a current away-reader anchor only when valid.
    /// - Dependencies: same owner and local eager native anchor.
    package func acknowledgeFreshInitialPublication(_ publication: PassiveStructuralPanelRuntime.Publication) -> Bool {
        let runtime = passiveStructuralRuntime
        guard runtime.freshInitialStamp == publication.stamp else { return true }
        guard !runtime.interacted,
              PassiveStructuralPanelRuntime.freshInitialNativeBottomConfirmed(
                controller: runtime.anchor, stamp: publication.stamp, presentedIDs: publication.ids) else {
            if let local = runtime.anchor.visibleAnchor(stamp: publication.stamp, presentedIDs: publication.ids),
               !local.isAtPhysicalBottom {
                // A valid away-reader receipt can preserve its current row
                // while exposing the canonical prefix; never issue a tail pin.
                restoreAfterFailedStructuralCorrection(publication: publication)
            } else {
                _ = rejectUnacknowledgedFreshOpening(stamp: publication.stamp)
            }
            return false
        }
        runtime.freshInitialStamp = nil
        return true
    }

    /// - Input: invalid native packet for a fresh unacknowledged opening.
    /// - Output: true if it was the current pending fresh projection.
    /// - What: expose canonical rows, no active history edits and no synthetic
    ///   scroll command when the first native receipt cannot be confirmed.
    /// - Dependencies: local runtime and passive publication pulse.
    package func rejectUnacknowledgedFreshOpening(stamp: StructuralStamp) -> Bool {
        let runtime = passiveStructuralRuntime
        guard runtime.freshInitialStamp == stamp else { return false }
        runtime.anchor.cancel()
        runtime.discardPendingProjection()
        passiveStructuralPublicationPulse = UUID()
        return true
    }
}

extension PassiveLazyStructuralPanelRuntime {
    /// - Input: same-read projection with its validated scope and raw tail.
    /// - Output: one bounded initial body or the existing ordinary fallback.
    /// - What: publish directly before any canonical viewport has been presented.
    /// - Dependencies: the structural candidate's owner, revision and database.
    func installFresh(_ projection: PassiveChatPresentationWindow, proof: PassiveFreshOpeningIntent.Proof,
                      rawIDs: [String], bridge: DatabaseBridge, generation: DatabaseStartupReadReceipt,
                      returning: Bool = false) {
        let scope = proof.scope
        guard installCandidate(window: projection, sourceRevision: proof.sourceRevision,
            scope: .init(owner: scope.owner, projectRoot: scope.projectRoot, hydrationVisitID: scope.hydrationVisitID),
            rawIDs: rawIDs, hiddenRawIDs: proof.coverage.hiddenRawIDs,
            bridge: bridge, generation: generation) else { return }
        candidate?.revalidatedCachedTail = returning
        window = projection
    }

    /// No canonical body preceded a bounded cold start. Wait for its own native receipt.
    var awaitsFreshInitial: Bool {
        candidate != nil && window != nil && acknowledged == nil && !isTransitionPending && navigation == nil
    }

    /// - Input: actual first body, native scroll registry and current mount.
    /// - Output: acknowledgement only for the unchanged projection at the physical bottom.
    /// - What: bind the first visible row and tail to a single live scroll view before allowing reveals.
    /// - Dependencies: native row markers, source revision and publication identity.
    func acknowledgeFreshInitial(_ publication: Publication, native: PassiveLazyPrependRuntime,
                                 ledger: PassiveChatRemountLedger) {
        guard awaitsFreshInitial, let window, desired == publication,
              publication.structuralRevision == window.revision, Self.exact(window.presentedIDs, publication.displayedIDs),
              let last = publication.displayedIDs.last,
              let tail = native.registry.sample(rowID: last, stamp: publication.stamp, ledger: ledger),
              tail.isAtPhysicalBottom,
              let first = native.registry.visibleAnchor(stamp: publication.stamp, ledger: ledger),
              first.isAtPhysicalBottom, first.lease == tail.lease, first.mapping == tail.mapping else { return }
        acknowledged = publication
        clearObservation(native: native)
        timeout?.cancel()
        timeout = nil
    }
}
