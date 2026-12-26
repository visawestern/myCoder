import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Passive re-hide is deliberately separate from the one-time opening cut.
/// It cannot trim active/canonical history or free a detached layout by
/// guessing its owner. A read-only stored span and real local viewport
/// confirm a newly proposed suffix after a full observed idle interval.
extension ChatPanelView {
    private struct StructuralIdleSample {
        let scope: PassiveStructuralPanelRuntime.Scope
        let window: PassiveChatPresentationWindow
        let publication: PassiveStructuralPanelRuntime.Publication
        let local: PassiveEagerViewportReceipt
        let authority: PassiveStructuralPanelRuntime.IdleAuthority
        let eligibleGroups: Set<String>
        let observedGroups: Set<String>
    }

    /// - Input: current passive panel state and existing exact local native receipt.
    /// - Output: one current visibility sample or nil on stale/unknown authority.
    /// - What: require the actual mounted eager publication, original initial
    ///   prefix, same source and local attachment; no global scroll authority.
    /// - Dependencies: ID-only presentation window and native viewport controller.
    private func currentStructuralIdleSample() -> StructuralIdleSample? {
        let runtime = passiveStructuralRuntime
        guard let scope = runtime.scope, let window = runtime.window,
              !runtime.initiallyHiddenDisplayIDs.isEmpty,
              runtime.expectedCorrection == nil, runtime.provisionalInitialTrim == nil,
              runtime.freshInitialStamp == nil,
              runtime.pendingNavigation == nil, runtime.installedSourceRevision == runtime.sourceRevision,
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              let database = PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge),
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              let published = runtime.published, runtime.desired == published,
              published.stamp.owner == scope.owner, published.stamp.revision == window.revision,
              published.stamp.layoutRevision == runtime.sourceRevision, published.ids == window.presentedIDs,
              let eligible = window.earlierRevealedGroupAnchors(
                baselineHiddenIDs: runtime.initiallyHiddenDisplayIDs),
              !eligible.isEmpty,
              let local = runtime.anchor.viewportReceipt(stamp: published.stamp, presentedIDs: published.ids),
              let observed = window.visibleEarlierGroupAnchors(
                baselineHiddenIDs: runtime.initiallyHiddenDisplayIDs, actualVisibleIDs: local.visibleIDs) else {
            return nil
        }
        let visit = PassiveStructuralIdleDeadline.Visit(owner: scope.owner, projectRoot: scope.projectRoot,
                                                        sourceRevision: runtime.sourceRevision,
                                                        attachmentID: local.attachmentID)
        let receipt = PassiveStructuralIdleDeadline.Publication(
            visit: visit, presentationRevision: window.revision, interactionID: local.interactionID,
            presentedIDs: published.ids)
        let authority = PassiveStructuralPanelRuntime.IdleAuthority(
            publication: receipt, viewportEpoch: local.viewportEpoch, panelInteractionID: runtime.interactionID,
            database: database)
        return StructuralIdleSample(scope: scope, window: window, publication: published, local: local,
                                    authority: authority, eligibleGroups: eligible, observedGroups: observed)
    }

    /// - Input: event-driven owner-local native transition/settle or acknowledged frame publication.
    /// - Output: observed older groups and at most one idle wake.
    /// - What: record only actual visible group intersections; away/movement
    ///   cancels deadline. A repeated exact true-bottom sample never resets it.
    /// - Dependencies: native viewport receipt and monotonic deadline.
    package func sampleStructuralIdleViewport() {
        let runtime = passiveStructuralRuntime
        guard !runtime.initiallyHiddenDisplayIDs.isEmpty, runtime.window != nil,
              runtime.expectedCorrection == nil, runtime.provisionalInitialTrim == nil,
              runtime.freshInitialStamp == nil else { return }
        guard let sample = currentStructuralIdleSample() else {
            runtime.cancelIdle(keepEncounters: false)
            return
        }
        let authority = sample.authority
        if let prior = runtime.idleAuthority, prior != authority {
            runtime.cancelIdle(keepEncounters: prior.publication.visit == authority.publication.visit
                               && prior.database == authority.database)
        }
        runtime.reconcileIdleEncounterDatabase(authority.database)
        runtime.idleDeadline.noteEncounter(visit: authority.publication.visit,
                                           observedGroupIDs: sample.observedGroups)
        guard sample.local.isAtPhysicalBottom, sample.local.isScrollable, sample.observedGroups.isEmpty else {
            runtime.cancelIdle(keepEncounters: true)
            return
        }
        // A read already claimed this exact idle ticket. Repeated native frame
        // callbacks cannot launch a second read or restart its interval.
        guard runtime.idleReadTask == nil else { return }
        guard let ticket = runtime.idleDeadline.beginIdle(
            publication: authority.publication, eligibleGroupIDs: sample.eligibleGroups,
            isAtPhysicalBottom: true, now: ContinuousClock().now) else { return }
        runtime.scheduleIdleWake(ticket: ticket, authority: authority, signal: $passiveStructuralIdleWakeID)
    }

    /// - Input: one monotonic wake ID signaled by the panel-local cancellable task.
    /// - Output: at most one short read-only full canonical history request.
    /// - What: re-check exact native bottom, visibility/interaction epochs and
    ///   current operational protection before consuming the one-shot deadline.
    /// - Dependencies: idle deadline, stored span API and current canonical capture.
    package func handleStructuralIdleWake(_ wakeID: UUID) {
        let runtime = passiveStructuralRuntime
        guard let ticket = runtime.idleTicket, ticket.id == wakeID,
              let oldAuthority = runtime.idleAuthority, runtime.idleReadTask == nil else { return }
        guard let sample = currentStructuralIdleSample() else {
            runtime.cancelIdle(keepEncounters: false)
            return
        }
        guard sample.authority == oldAuthority else {
            runtime.cancelIdle(keepEncounters: sample.authority.publication.visit == oldAuthority.publication.visit
                               && sample.authority.database == oldAuthority.database)
            // A coalesced native away/return can change the epoch without
            // another callback. A fresh exact bottom starts a new full interval.
            sampleStructuralIdleViewport()
            return
        }
        guard sample.local.isAtPhysicalBottom, sample.local.isScrollable, sample.observedGroups.isEmpty,
              canStartStructuralRead(scope: sample.scope),
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: sample.scope.owner.chatID, visitID: sample.scope.hydrationVisitID) else {
            runtime.cancelIdle(keepEncounters: sample.authority.publication.visit == oldAuthority.publication.visit
                               && sample.authority.database == oldAuthority.database)
            return
        }
        let raw = messageStore.messages
        let displayed = ChatFeedRenderLogic.snapshot(from: raw)
        let count = raw.lazy.filter { $0.role == .user }.count
        guard count > 10, raw.count <= 250,
              displayed.messages.map(\.id) == sample.window.canonicalIDs,
              let request = PassiveStructuralSpanReceipt.capture(
                raw: raw, displayed: displayed, owner: sample.scope.owner,
                projectRoot: sample.scope.projectRoot, revision: runtime.sourceRevision,
                protectedIDs: rawProtection.union(sample.local.visibleIDs)) else { return }
        let claimNow = ContinuousClock().now
        guard let authorized = runtime.idleDeadline.take(
            ticket: ticket, publication: sample.authority.publication,
            eligibleGroupIDs: sample.eligibleGroups, isAtPhysicalBottom: true, now: claimNow) else { return }
        runtime.idleDiagnosticCapture?.recordClaim(ticketID: ticket.id, now: claimNow,
                                                   groupCount: authorized.count)

        let bridge = appState.databaseBridge
        guard oldAuthority.database.matches(bridge) else {
            runtime.cancelIdle(keepEncounters: false)
            return
        }
        startStructuralIdleSpanRead(sample: sample, ticket: ticket, request: request,
                                    authorized: authorized, oldAuthority: oldAuthority,
                                    bridge: bridge, count: count, runtime: runtime)
    }

    /// - Input: already claimed ticket and validated current read authority.
    /// - Output: one cancellable local read task, with its original cleanup.
    /// - What: read the same full span and pass the exact result to admission.
    /// - Dependencies: database generation, local runtime, detached read.
    private func startStructuralIdleSpanRead(
        sample: StructuralIdleSample, ticket: PassiveStructuralIdleDeadline.Ticket,
        request: PassiveStructuralSpanReceipt.Capture, authorized: Set<String>,
        oldAuthority: PassiveStructuralPanelRuntime.IdleAuthority, bridge: DatabaseBridge,
        count: Int, runtime: PassiveStructuralPanelRuntime
    ) {
        let expectedGeneration = oldAuthority.database.generation
        runtime.idleReadTask = Task { @MainActor in
            defer {
                if runtime.idleTicket == ticket { runtime.idleReadTask = nil }
            }
            let read = Task.detached(priority: .utility) { () -> LocalDisplayHistorySpan? in
                guard bridge.db.startupReadReceipt == expectedGeneration else { return nil }
                do {
                    let span = try bridge.db.readLocalDisplayHistorySpan(
                        sessionID: sample.scope.owner.chatID, userAnchorCount: count)
                    guard bridge.db.startupReadReceipt == expectedGeneration else { return nil }
                    return span
                } catch {
                    return nil
                }
            }
            let span = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled, runtime.idleTicket == ticket, let span else { return }
            admitStructuralIdleRead(span, ticket: ticket, request: request, authorized: authorized,
                                    expectedAuthority: oldAuthority, bridge: bridge)
        }
    }

    /// - Input: consumed exact idle ticket and current full canonical SQL span.
    /// - Output: at most one provisional native shorter suffix publication.
    /// - What: same native owner/attachment/epoch, current full storage proof,
    ///   all raw protections and offscreen candidate must still be valid.
    /// - Dependencies: typed stored receipt, exact idle claim and native anchor.
    private func admitStructuralIdleRead(
        _ span: LocalDisplayHistorySpan, ticket: PassiveStructuralIdleDeadline.Ticket,
        request: PassiveStructuralSpanReceipt.Capture, authorized: Set<String>,
        expectedAuthority: PassiveStructuralPanelRuntime.IdleAuthority, bridge: DatabaseBridge
    ) {
        let runtime = passiveStructuralRuntime
        guard appState.databaseBridge === bridge, runtime.idleAuthority == expectedAuthority else { return }
        guard expectedAuthority.database.matches(bridge) else {
            runtime.cancelIdle(keepEncounters: false)
            return
        }
        guard let sample = currentStructuralIdleSample() else {
            runtime.cancelIdle(keepEncounters: false)
            return
        }
        guard sample.authority == expectedAuthority else {
            runtime.cancelIdle(keepEncounters: sample.authority.publication.visit == expectedAuthority.publication.visit
                               && sample.authority.database == expectedAuthority.database)
            sampleStructuralIdleViewport()
            return
        }
        guard sample.local.isAtPhysicalBottom, sample.local.isScrollable, sample.observedGroups.isEmpty,
              canStartStructuralRead(scope: sample.scope),
              runtime.idleDeadline.isClaimCurrent(ticket: ticket, publication: sample.authority.publication,
                                                  eligibleGroupIDs: sample.eligibleGroups,
                                                  isAtPhysicalBottom: true),
              let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: sample.scope.owner.chatID, visitID: sample.scope.hydrationVisitID) else { return }
        let raw = messageStore.messages
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        guard let current = PassiveStructuralSpanReceipt.capture(
            raw: raw, displayed: canonical, owner: sample.scope.owner, projectRoot: sample.scope.projectRoot,
            revision: runtime.sourceRevision, protectedIDs: rawProtection.union(sample.local.visibleIDs)),
              let receipt = PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
                span: span, requested: request, current: current),
              let evidence = PassiveChatPresentationWindow.Evidence.validated(
                receipt: receipt, canonical: canonical, owner: sample.scope.owner,
                projectRoot: sample.scope.projectRoot, sourceRevision: runtime.sourceRevision,
                protectedDisplayIDs: rawProtection.intersection(receipt.canonicalDisplayedIDs)
                    .union(sample.local.visibleIDs),
                confirmedBottom: true, searchingOrSeeking: false),
              let candidate = sample.window.idleRehideCandidate(
                canonical: canonical, evidence: evidence,
                baselineHiddenIDs: runtime.initiallyHiddenDisplayIDs, authorizedGroupIDs: authorized),
              candidate.presentedIDs.count < sample.publication.ids.count,
              Set(candidate.presentedIDs).isSuperset(of: sample.local.visibleIDs),
              let firstVisible = sample.publication.ids.firstIndex(where: { sample.local.visibleIDs.contains($0) }),
              firstVisible - (sample.publication.ids.count - candidate.presentedIDs.count) >= 2,
              let anchor = runtime.anchor.visibleAnchor(
                stamp: sample.publication.stamp, presentedIDs: sample.publication.ids),
              anchor.isAtPhysicalBottom, anchor.visibleIDs == sample.local.visibleIDs else { return }
        stageStructuralIdleTrim(candidate: candidate, sample: sample, anchor: anchor, runtime: runtime)
    }

    /// - Input: already validated idle candidate and exact current native anchor.
    /// - Output: one armed provisional passive publication, or no change.
    /// - What: retain the prior accepted window and exact scoped release receipt.
    /// - Dependencies: native correction and local passive runtime.
    private func stageStructuralIdleTrim(
        candidate: PassiveChatPresentationWindow, sample: StructuralIdleSample,
        anchor: PassiveEagerRevealAnchorController.Anchor, runtime: PassiveStructuralPanelRuntime
    ) {
        let stamp = StructuralStamp(owner: sample.scope.owner, revision: candidate.revision,
                                    layoutRevision: runtime.sourceRevision, projectRoot: sample.scope.projectRoot)
        guard runtime.anchor.arm(anchor, newStamp: stamp, expectedPresentedIDs: candidate.presentedIDs,
                                 allowBottom: true) else { return }
        // Treat idle trim as another provisional presentation, not a storage
        // eviction. The ordinary first-body mayPublishArmed gate and exact
        // native completion still decide; prepublication cancel keeps the old
        // acknowledged broader view.
        let removedCount = sample.publication.ids.count - candidate.presentedIDs.count
        let removedIDs = Set(sample.publication.ids.prefix(removedCount))
        runtime.window = candidate
        runtime.expectCorrection(stamp, previousWindow: sample.window)
        runtime.expectedIdleTrimStamp = stamp
        runtime.pendingIdlePoolRelease = .init(stamp: stamp, removedDisplayIDs: removedIDs,
                                               panelInteractionID: sample.authority.panelInteractionID,
                                               oldAuthority: sample.authority)
        runtime.idleDiagnosticCapture?.recordPrepared(correctionRevision: stamp.revision, hiddenRows: removedCount)
        passiveStructuralPublicationPulse = UUID()
    }

    /// - Input: exact first changed body stamp and candidate presented IDs.
    /// - Output: true only when this idle trim still owns its strict old viewport;
    ///   ordinary non-idle transitions follow their existing native gate.
    /// - What: revalidate actual visible onscreen attachment, interaction and
    ///   epoch from the expired receipt before a shorter document can be issued.
    /// - Dependencies: pending idle authority and owner-local viewport receipt.
    package func canPublishIdleTrim(stamp: StructuralStamp, presentedIDs: [String]) -> Bool {
        let runtime = passiveStructuralRuntime
        guard runtime.expectedIdleTrimStamp == stamp else { return runtime.pendingIdlePoolRelease == nil }
        guard let release = runtime.pendingIdlePoolRelease, release.stamp == stamp else { return false }
        let old = release.oldAuthority
        guard runtime.freshInitialStamp == nil, old.database.matches(appState.databaseBridge),
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              runtime.interactionID == old.panelInteractionID,
              let prior = runtime.published, runtime.desired == prior,
              prior.stamp.owner == old.publication.visit.owner,
              prior.stamp.revision == old.publication.presentationRevision,
              prior.stamp.layoutRevision == old.publication.visit.sourceRevision,
              prior.stamp.projectRoot.utf8.elementsEqual(old.publication.visit.projectRoot.utf8),
              prior.ids.count == old.publication.presentedIDs.count,
              zip(prior.ids, old.publication.presentedIDs).allSatisfy({ $0.0.utf8.elementsEqual($0.1.utf8) }),
              let local = runtime.anchor.viewportReceipt(stamp: prior.stamp, presentedIDs: prior.ids),
              local.attachmentID == old.publication.visit.attachmentID,
              local.interactionID == old.publication.interactionID, local.viewportEpoch == old.viewportEpoch,
              local.isAtPhysicalBottom, local.isScrollable,
              release.removedDisplayIDs.isDisjoint(with: local.visibleIDs),
              local.visibleIDs.isSubset(of: Set(presentedIDs)) else { return false }
        return true
    }

    /// - Input: exact idle-specific native trim acknowledgement and removed display IDs.
    /// - Output: at most two exact detached-pool release attempts (ack, then one next turn).
    /// - What: use the same scene-bound pool/row owner as rendered text; a
    ///   late user movement, mount/source/protection change prevents release.
    ///   Already-live or later-returned layouts are not promised to be freed.
    /// - Dependencies: fresh viewport receipt and exact pool authorization overload.
    package func releaseAcknowledgedIdleRows(_ release: PassiveStructuralPanelRuntime.IdlePoolRelease) {
        passiveStructuralRuntime.idleDiagnosticCapture?.recordAcknowledged(correctionRevision: release.stamp.revision)
        guard let first = releaseDetachedIdleRowsIfCurrent(release) else { return }
        DispatchQueue.main.async {
            _ = releaseDetachedIdleRowsIfCurrent(release, requiredViewport: first.viewport)
        }
    }

    /// - Input: immutable accepted idle trim receipt.
    /// - Output: count of actually removed detached layouts or nil if stale/unknown.
    /// - What: verify exact still-hidden row IDs, native bottom, source/protection,
    ///   scene lease and pool identity before removing only matching detached content.
    /// - Dependencies: bound row provenance, local native receipt and scene pool.
    private func releaseDetachedIdleRowsIfCurrent(
        _ release: PassiveStructuralPanelRuntime.IdlePoolRelease, requiredViewport: PassiveEagerViewportReceipt? = nil
    ) -> (viewport: PassiveEagerViewportReceipt, released: Int)? {
        let runtime = passiveStructuralRuntime
        guard let scope = runtime.scope, let window = runtime.window, let published = runtime.published,
              runtime.desired == published, published.stamp == release.stamp,
              runtime.expectedCorrection == nil, runtime.pendingNavigation == nil, runtime.freshInitialStamp == nil,
              release.oldAuthority.database.matches(appState.databaseBridge),
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              runtime.interactionID == release.panelInteractionID,
              scope.owner == release.stamp.owner,
              scope.projectRoot.utf8.elementsEqual(release.stamp.projectRoot.utf8),
              window.owner == release.stamp.owner, window.revision == release.stamp.revision,
              runtime.sourceRevision == release.stamp.layoutRevision,
              runtime.installedSourceRevision == runtime.sourceRevision,
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              !visibleSessionIsStreaming, !messageStore.hasUnsavedHistoryChanges,
              !messageStore.isPagingOlder, !messageStore.isLoadingMessages,
              !release.removedDisplayIDs.isEmpty,
              release.removedDisplayIDs.isSubset(of: Set(window.canonicalIDs.prefix(window.hiddenPrefixCount))),
              release.removedDisplayIDs.isDisjoint(with: published.ids),
              let local = runtime.anchor.viewportReceipt(stamp: published.stamp, presentedIDs: published.ids),
              local.isAtPhysicalBottom, release.removedDisplayIDs.isDisjoint(with: local.visibleIDs),
              requiredViewport == nil || requiredViewport == local else { return nil }
        guard let rawProtection = messageStore.passiveStructuralProtectedHistoryIDs(
            sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID),
              rawProtection.isDisjoint(with: runtime.initiallyHiddenRawIDs),
              rawProtection.isSubset(of: Set(messageStore.messages.map(\.id))) else {
            // Protection can change independently of the message publisher.
            // No cache purge and restore the canonical passive feed.
            runtime.anchor.cancel()
            runtime.discardPendingProjection()
            passiveStructuralPublicationPulse = UUID()
            return nil
        }
        guard release.oldAuthority.database.matches(bridge),
              passiveScrollSceneID == release.stamp.owner.windowID,
              let pool = passiveStructuralUIServices?.textViewPool,
              let authorization = passiveStructuralPoolAuthorization,
              authorization.ownerID == release.stamp.owner.windowID else { return nil }
        let diagnosticBefore = runtime.idleDiagnosticCapture?.wantsPoolCounts(correctionRevision: release.stamp.revision) == true
            ? idleDetachedDiagnosticCount(pool: pool, release: release) : nil
        let detached = pool.releaseDetachedRows(display: release.stamp.owner, authorizedMessageIDs: release.removedDisplayIDs,
                                                returnedAtOrBefore: ContinuousClock().now, authorization: authorization)
        if let scene = workspaceRenderedRows, messageStore.renderedRows === scene.store {
            scene.releaseDetachedRows(detached, expectedOwner: release.stamp.owner, pool: pool,
                                      authorization: authorization)
        }
        let released = detached.releasedViewCount
        if let diagnosticBefore {
            runtime.idleDiagnosticCapture?.recordRelease(correctionRevision: release.stamp.revision,
                before: diagnosticBefore, after: idleDetachedDiagnosticCount(pool: pool, release: release), released: released)
        }
        return (local, released)
    }

    /// - Input: existing authorized passive release and its actual native pool.
    /// - Output: detached entry count for exactly those owner/row receipts.
    /// - What: opt-in diagnostics only; no payload, mounted view or RAM estimate.
    /// - Dependencies: existing byte-exact pool occupancy.
    private func idleDetachedDiagnosticCount(pool: RenderedTextViewPool,
                                            release: PassiveStructuralPanelRuntime.IdlePoolRelease) -> Int {
        release.removedDisplayIDs.reduce(0) { count, id in
            count + pool.occupancy(receipt: .init(display: release.stamp.owner, messageID: id))
        }
    }
}
