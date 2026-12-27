import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: current ordinary lazy body. - Output: cheap read eligibility, not native authority.
    /// - What: do not register marker callbacks for permanently ineligible bodies.
    /// - Dependencies: existing navigator, canonical row and draft facts.
    package func canObservePostSettleLazyStructural(publication: PassiveLazyPrependRuntime.Publication) -> Bool {
        let runtime = passiveLazyStructural
        let raw = messageStore.messages
        return !runtime.hasState && !runtime.hasPendingRead && runtime.postReadAttemptScope != publication.scope
            && !passiveStructuralRuntime.interacted && publication == runtime.desired
            && publication.structuralRevision == nil && publication.stamp.sourceRevision == passiveStructuralRuntime.sourceRevision
            && messageStore.passiveLocalNavigatorReady && !messageStore.visibleUsesEagerFeedStack
            && messageStore.visibleTotalMessageCount > 250 && raw.count == 60 && raw.first?.role == .user
            && raw.lazy.filter({ $0.role == .user }).prefix(11).count == 11
            && messageText.isEmpty && attachmentStore.attachedFiles.isEmpty && attachmentStore.attachedImages.isEmpty
            && !appState.serverConnected && !visibleSessionIsStreaming && !appState.isLoading
            && !messageStore.hasUnsavedHistoryChanges && focusLoadingTask == nil && queuedEditSessionID == nil
    }

    /// - Input: actual current canonical lazy publication after the navigator settles.
    /// - Output: one bounded current-source read, never a physical scroll command.
    /// - What: old source publications are never relabeled; only actual current bottom,
    ///   no user interaction and a complete resident ten-group suffix initiate this read.
    /// - Dependencies: native local marker registry, read-only storage span and exact owner.
    package func startPostSettleLazyStructuralReadIfNeeded(publication: PassiveLazyPrependRuntime.Publication) {
        let runtime = passiveLazyStructural
        guard runtime.postReadID == nil, canObservePostSettleLazyStructural(publication: publication),
              let scope = passiveStructuralRuntime.scope,
              let bridge = messageStore.dbBridge as? DatabaseBridge,
              let generation = bridge.db.startupReadReceipt,
              let capture = capturePostSettleLazyRead(publication: publication, scope: scope,
                                                      bridge: bridge, generation: generation) else { return }
        runtime.postReadAttemptScope = publication.scope
        let id = UUID()
        runtime.postReadID = id
        runtime.postReadTask = Task { @MainActor in
            defer {
                if runtime.postReadID == id {
                    runtime.postReadID = nil
                    runtime.postReadTask = nil
                }
            }
            let read = Task.detached(priority: .utility) { () -> LocalDisplayHistorySpan? in
                try? bridge.db.readBoundedLocalDisplayTail( // best-effort: unavailable proof keeps the canonical feed.
                    sessionID: scope.owner.chatID, expectedGeneration: generation)
            }
            let span = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard !Task.isCancelled, runtime.postReadID == id, let span else { return }
            admitPostSettleLazyRead(span, requested: capture, publication: publication, scope: scope,
                                    bridge: bridge, generation: generation)
        }
    }

    /// - Input: exact live owner, source publication and DB generation.
    /// - Output: bounded canonical data capture or nil before any database work.
    /// - What: no read for short/remote/streaming/protected/away/seek/incomplete
    ///   tails; a real top-visible retained lead-in prevents hiding visible rows.
    /// - Dependencies: original canonical feed and actual local native samples.
    private func capturePostSettleLazyRead(
        publication: PassiveLazyPrependRuntime.Publication, scope: PassiveStructuralPanelRuntime.Scope,
        bridge: DatabaseBridge, generation: DatabaseStartupReadReceipt
    ) -> PassiveStructuralSpanReceipt.Capture? {
        guard postSettleLazyReadStillEligible(publication: publication, scope: scope,
                                               bridge: bridge, generation: generation),
              let top = passiveLazyPrepend.registry.visibleAnchor(stamp: publication.stamp,
                                                                   ledger: passiveScrollRemountLedger),
              top.isAtPhysicalBottom, top.maxOffsetY >= 1 / top.scale,
              top.viewportY <= 0, top.viewportY + top.rowHeight > 0,
              let last = publication.displayedIDs.last,
              let tail = passiveLazyPrepend.registry.sample(rowID: last, stamp: publication.stamp,
                                                            ledger: passiveScrollRemountLedger),
              tail.isAtPhysicalBottom, tail.lease == top.lease, tail.mapping == top.mapping else { return nil }
        let raw = messageStore.messages
        let canonical = ChatFeedRenderLogic.snapshot(from: raw)
        let revision = passiveStructuralRuntime.sourceRevision
        guard canonical.count <= 60,
              PassiveLazyStructuralPanelRuntime.exact(raw.map(\.id), publication.rawIDs),
              PassiveLazyStructuralPanelRuntime.exact(canonical.messages.map(\.id), publication.displayedIDs),
              let earliest = raw.lazy.filter({ $0.role == .user }).suffix(10).first,
              let start = publication.displayedIDs.firstIndex(where: { $0.utf8.elementsEqual(earliest.id.utf8) }),
              let visible = publication.displayedIDs.firstIndex(where: { $0.utf8.elementsEqual(top.rowID.utf8) }),
              visible >= start + 2 else { return nil }
        return PassiveStructuralSpanReceipt.capture(raw: raw, displayed: canonical, owner: scope.owner,
            projectRoot: scope.projectRoot, revision: revision, protectedIDs: [])
    }

    /// - Input: one current ordinary source, root and prepared local bridge.
    /// - Output: true only for existing resident 60-row local tail after the navigator.
    /// - What: no generic-source bypass, no pending interaction, read, or active state.
    /// - Dependencies: current canonical flags and bounded IDs, before native scan.
    private func postSettleLazyReadStillEligible(
        publication: PassiveLazyPrependRuntime.Publication, scope: PassiveStructuralPanelRuntime.Scope,
        bridge: DatabaseBridge, generation: DatabaseStartupReadReceipt
    ) -> Bool {
        let runtime = passiveStructuralRuntime
        let raw = messageStore.messages
        guard !passiveLazyStructural.hasState, !runtime.interacted,
              publication == passiveLazyStructural.desired, publication.structuralRevision == nil,
              publication.stamp.sourceRevision == runtime.sourceRevision,
              publication.scope.owner == scope.owner,
              publication.scope.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              publication.scope.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              publication.scope.hydrationVisitID == scope.hydrationVisitID,
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.hasCompletedPassiveLocalHistory(sessionID: scope.owner.chatID,
                                                           visitID: scope.hydrationVisitID),
              appState.selectedSession?.id.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              messageStore.dbBridge === bridge, appState.databaseBridge === bridge,
              bridge.db.startupReadReceipt == generation,
              messageStore.passiveLocalNavigatorReady, !messageStore.visibleUsesEagerFeedStack,
              messageStore.visibleTotalMessageCount > 250, raw.count == 60, raw.first?.role == .user,
              raw.lazy.filter({ $0.role == .user }).prefix(11).count == 11,
              canStartStructuralRead(scope: scope), !appState.isLoading,
              messageText.isEmpty, attachmentStore.attachedFiles.isEmpty, attachmentStore.attachedImages.isEmpty,
              focusLoadingTask == nil, queuedEditSessionID == nil,
              !messageStore.streamingSessionIDs.contains(scope.owner.chatID),
              let protected = messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: scope.owner.chatID, visitID: scope.hydrationVisitID), protected.isEmpty else { return false }
        // Never retain a second unbounded copy of source payload for a passive read.
        var remaining = 524_288
        for message in raw {
            for length in [message.id.utf8.count, message.content.utf8.count, message.reasoning.utf8.count] {
                guard length <= remaining else { return false }
                remaining -= length
            }
        }
        return true
    }

    /// - Input: one completed fresh bounded SQL span and its exact request capture.
    /// - Output: a current candidate only; actual local trim still performs its own native checks.
    /// - What: any post-read source/input/DB/geometry/payload mutation fails open.
    ///   No reading-anchor, active data or context mutation occurs here.
    /// - Dependencies: current source receipt, full-span evidence and lazy runtime.
    private func admitPostSettleLazyRead(
        _ span: LocalDisplayHistorySpan, requested: PassiveStructuralSpanReceipt.Capture,
        publication: PassiveLazyPrependRuntime.Publication, scope: PassiveStructuralPanelRuntime.Scope,
        bridge: DatabaseBridge, generation: DatabaseStartupReadReceipt
    ) {
        guard let currentScope = passiveStructuralRuntime.scope,
              currentScope.owner == scope.owner,
              currentScope.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              currentScope.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              currentScope.hydrationVisitID == scope.hydrationVisitID,
              let current = capturePostSettleLazyRead(publication: publication, scope: currentScope,
                                                      bridge: bridge, generation: generation),
              let receipt = PassiveStructuralSpanReceipt.validateCanonicalTailSpan(
                span: span, requested: requested, current: current) else { return }
        let canonical = ChatFeedRenderLogic.snapshot(from: messageStore.messages)
        guard let evidence = PassiveChatPresentationWindow.Evidence.validated(
            receipt: receipt, canonical: canonical, owner: currentScope.owner,
            projectRoot: currentScope.projectRoot, sourceRevision: passiveStructuralRuntime.sourceRevision,
            protectedDisplayIDs: [], confirmedBottom: true, searchingOrSeeking: false) else { return }
        let window = PassiveChatPresentationWindow(canonical: canonical, evidence: evidence)
        guard window.hasHiddenCanonicalRows else { return }
        let runtime = passiveLazyStructural
        guard runtime.installCandidate(window: window, sourceRevision: receipt.revision,
            scope: publication.scope, rawIDs: receipt.canonicalRawIDs, hiddenRawIDs: receipt.hiddenRawIDs,
            bridge: bridge, generation: generation) else { return }
        retryLazyStructuralTrimAtBottom()
    }
}
