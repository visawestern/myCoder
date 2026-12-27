import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage
import SwiftUI

package struct OrdinaryLatestTenPending {
    package let id: UUID
    package let nativeID: UUID
    package let stamp: PassiveLazyPrependStamp
}

/// The next independently local input can ask for a new long-tail proof.
/// A wheel's later settled callback is not a second gesture.
package struct OrdinaryLatestTenRecoveryInput {
    private var consumesFirstSettledEdge: Bool

    package init(failedWheel: Bool) {
        consumesFirstSettledEdge = failedWheel
    }

    /// - Input: an already exact owner-local native wheel event's phases.
    /// - Output: only a new non-momentum wheel gesture or discrete wheel input.
    /// - What: continuing trackpad motion/deceleration cannot revive the denied request.
    /// - Dependencies: NSEvent scroll phases; clip ownership is checked by the caller.
    package func permitsWheel(phase: NSEvent.Phase, momentum: NSEvent.Phase) -> Bool {
        momentum.isEmpty && (phase.isEmpty || phase.contains(.began))
    }

    /// - Input: a genuine native user-driven-to-idle settled edge.
    /// - Output: false once if it could still belong to the failed wheel.
    /// - What: the subsequent edge is a separate user gesture, not layout.
    /// - Dependencies: ChatScrollSystemSignals user-settled callback.
    package mutating func permitsSettled() -> Bool {
        guard consumesFirstSettledEdge else { return true }
        consumesFirstSettledEdge = false
        return false
    }
}

package struct OrdinaryLatestTenOwnerKey: Equatable {
    let scene: UUID?
    let chat: Data?
    let selectedChat: Data?
    let directory: Data?
    let workspace: Data?
    let route: Data
    let visit: UUID
    let bridge: ObjectIdentifier
}

extension ChatPanelView {
    package var ordinaryLatestTenOwnerKey: OrdinaryLatestTenOwnerKey {
        .init(scene: passiveScrollSceneID, chat: messageStore.currentSessionID.map { Data($0.utf8) },
              selectedChat: appState.selectedSession.map { Data($0.id.utf8) },
              directory: appState.selectedSession.map { Data($0.directory.utf8) },
              workspace: appState.selectedWorkspace.map { Data($0.path.utf8) },
              route: Data(appState.toolWorkingDirectory.utf8), visit: messageStore.partsHydrationVisitID,
              bridge: ObjectIdentifier(appState.databaseBridge))
    }

    /// - Input: actual changed owner or disappearing ordinary native publication.
    /// - Output: clear only this exact pending read and its native reservation.
    /// - What: a new visit never waits for a detached old reader; old results
    ///   cannot mutate or revoke the newer request.
    /// - Dependencies: one local read ID and exact native page ID.
    package func revokeOrdinaryLatestTenRead(expectedStamp: PassiveLazyPrependStamp? = nil) {
        // An actual owner change or the still-current lazy branch's teardown
        // drops its lightweight witness. An older branch cannot clear a new owner's proof.
        if expectedStamp == nil || expectedStamp == passiveLazyPrepend.registry.stamp {
            ordinaryLatestTenWitness = nil
            ordinaryLatestTenRecovery = nil
        }
        guard let pending = ordinaryLatestTenPending,
              expectedStamp.map({ $0 == pending.stamp }) != false else { return }
        ordinaryLatestTenPending = nil
        passiveLazyPrepend.finishPage(requestID: pending.nativeID, applied: false)
    }

    /// - Input: an existing ordinary near-top snapshot which would otherwise page.
    /// - Output: whether the exact latest-ten path owns the next local user request.
    /// - What: no registry scan on ordinary far-from-top snapshots, and no
    ///   suppression of the existing path if a native reading row is unavailable.
    /// - Dependencies: exact local marker and pending metadata read.
    package var shouldDeferOrdinaryLatestTenAutomaticPaging: Bool {
        if ordinaryLatestTenPending != nil { return true }
        if inlineHistoryOwnsPaging { return true }
        guard ordinaryLatestTenMayNeedProof, let stamp = passiveLazyPrepend.registry.stamp,
              let sample = passiveLazyPrepend.registry.visibleAnchor(stamp: stamp, ledger: passiveScrollRemountLedger)
        else { return false }
        return !sample.isAtPhysicalBottom
    }

    /// - Input: actual current ordinary lazy local tail.
    /// - Output: whether it may still be missing part of the latest ten requests.
    /// - What: bounded raw metadata only; no extra SQL for normal ineligible
    ///   chats, active generation, a proven eleventh resident anchor or a middle window.
    /// - Dependencies: current scene and ordinary native publication.
    package var ordinaryLatestTenMayNeedProof: Bool {
        guard !messageStore.visibleUsesEagerFeedStack, !passiveLazyStructural.hasState,
              let chat = messageStore.currentSessionID, !chat.isEmpty,
              let scene = passiveScrollSceneID, let stamp = passiveLazyPrepend.registry.stamp,
              stamp.owner.windowID == scene, stamp.owner.chatID.utf8.elementsEqual(chat.utf8),
              stamp.hydrationVisitID == messageStore.partsHydrationVisitID,
              stamp.sourceRevision == passiveStructuralRuntime.sourceRevision,
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === appState.databaseBridge,
              workspacePassiveVisualHistory?.source(sceneID: scene, bridge: bridge) != nil,
              let workspace = appState.selectedWorkspace,
              workspace.path.utf8.elementsEqual(appState.toolWorkingDirectory.utf8),
              let selected = appState.selectedSession, selected.id.utf8.elementsEqual(chat.utf8),
              !selected.directory.isEmpty, messageStore.visibleWindowStart != nil,
              PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
                resident: messageStore.messages, hasOlderRows: messageStore.hasMoreMessages) else { return false }
        let scope = PassiveVisualHistoryScope(owner: stamp.owner, projectRoot: workspace.path,
            sessionDirectory: selected.directory, hydrationVisitID: stamp.hydrationVisitID,
            sourceRevision: stamp.sourceRevision)
        // The initial bounded tail needs the V5 proof. Actual prior receipts
        // allow new 40-row keyset steps without a total-chain cap.
        let canProve = messageStore.messages.count < 130 || ordinaryLatestTenWitness?.belongs(to: scope) == true
        return canProve && ordinaryLatestTenStable(chat: chat, allowOwnPaging: false)
    }

    /// - Input: exact actual local chat and this own page's paging status.
    /// - Output: true only for an idle, fully loaded local tail.
    /// - What: protected/unsaved/active or remote data keeps existing paths.
    /// - Dependencies: actual MessageStore state and stored local visit.
    private func ordinaryLatestTenStable(chat: String, allowOwnPaging: Bool) -> Bool {
        messageStore.hasCompletedPassiveLocalHistory(sessionID: chat, visitID: messageStore.partsHydrationVisitID)
            && messageStore.hasMoreMessages && !messageStore.hasNewerMessages
            && !messageStore.isLoadingMessages && !messageStore.isLoadingOlder
            && (allowOwnPaging || !messageStore.isPagingOlder)
            && !messageStore.hasUnsavedHistoryChanges && !visibleSessionIsStreaming
            && !appState.serverConnected && !appState.isLoading
            && messageStore.passiveStructuralProtectedHistoryIDs(
                sessionID: chat, visitID: messageStore.partsHydrationVisitID)?.isEmpty == true
    }

    /// - Input: exact actual selected scene and bounded raw window.
    /// - Output: an owner-local source capture with no explicit-preview selection mutation.
    /// - What: use the ordinary native owner and exact current source revision;
    ///   never change the scene's saved-history browser selection or backend chat.
    /// - Dependencies: persisted route and actual raw resident IDs/roles.
    func ordinaryLatestTenCapture() -> PassiveOrdinaryLatestTenNavigation.Capture? {
        guard ordinaryLatestTenMayNeedProof, let stamp = passiveLazyPrepend.registry.stamp,
              let workspace = appState.selectedWorkspace, let selected = appState.selectedSession,
              let start = messageStore.visibleWindowStart,
              let bridge = messageStore.dbBridge as? DatabaseBridge,
              let source = workspacePassiveVisualHistory?.source(sceneID: passiveScrollSceneID, bridge: bridge) else { return nil }
        let scope = PassiveVisualHistoryScope(owner: stamp.owner, projectRoot: workspace.path,
            sessionDirectory: selected.directory, hydrationVisitID: stamp.hydrationVisitID,
            sourceRevision: stamp.sourceRevision)
        return .init(source: source, scope: scope, bridge: bridge,
            rawKeys: PassiveVisualHistorySource.residentKeys(messageStore.messages),
            windowStart: start, nativeStamp: stamp,
            witness: ordinaryLatestTenWitness.flatMap { $0.belongs(to: scope) ? $0 : nil })
    }

    /// - Input: immutable local capture and whether its own normal read is paging.
    /// - Output: true only for the same current scene/bridge/visit/revision/raw suffix.
    /// - What: exact UTF-8 changes or a foreign publication revoke this page.
    /// - Dependencies: same current native body and local persisted route.
    func ordinaryLatestTenCaptureIsCurrent(_ capture: PassiveOrdinaryLatestTenNavigation.Capture,
                                                    allowOwnPaging: Bool) -> Bool {
        let scope = capture.scope
        guard passiveScrollSceneID == scope.owner.windowID,
              passiveLazyPrepend.registry.stamp == capture.nativeStamp,
              passiveStructuralRuntime.sourceRevision == scope.sourceRevision,
              appState.databaseBridge === capture.bridge,
              let bridge = messageStore.dbBridge as? DatabaseBridge, bridge === capture.bridge,
              workspacePassiveVisualHistory?.source(sceneID: scope.owner.windowID, bridge: bridge) === capture.source,
              let selected = appState.selectedSession, selected.id.utf8.elementsEqual(scope.owner.chatID.utf8),
              selected.directory.utf8.elementsEqual(scope.sessionDirectory.utf8),
              appState.selectedWorkspace?.path.utf8.elementsEqual(scope.projectRoot.utf8) == true,
              appState.toolWorkingDirectory.utf8.elementsEqual(scope.projectRoot.utf8),
              messageStore.currentSessionID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              messageStore.partsHydrationVisitID == scope.hydrationVisitID,
              messageStore.visibleWindowStart == capture.windowStart,
              PassiveVisualHistorySource.residentKeys(messageStore.messages) == capture.rawKeys else { return false }
        return ordinaryLatestTenStable(chat: scope.owner.chatID, allowOwnPaging: allowOwnPaging)
    }

    /// - Input: genuine wheel in this scene or the actual local user-scroll-settled callback.
    /// - Output: whether this request belongs to the verified ordinary local navigation path.
    /// - What: a foreign event, layout-only wake or in-flight page must never
    ///   become a second page request via the shared scroll bridge.
    /// - Dependencies: exact local visible anchor and standard near-top threshold.
    @discardableResult
    package func requestOrdinaryLatestTenPage(event: NSEvent? = nil) -> Bool {
        if ordinaryLatestTenPending != nil { return true }
        if requestInlineHistory(event: event) { return true }
        guard let capture = ordinaryLatestTenCapture() else { return false }
        let registry = passiveLazyPrepend.registry
        let sample: PassiveLazyNativeRowSample?
        if let event {
            guard event.type == .scrollWheel,
                  registry.ownsWheel(window: event.window, location: event.locationInWindow,
                                    stamp: capture.nativeStamp, ledger: passiveScrollRemountLedger) else { return true }
            sample = registry.wheelSample(window: event.window, location: event.locationInWindow,
                                          stamp: capture.nativeStamp, ledger: passiveScrollRemountLedger)
            // A genuinely local wheel with no realized reading row still
            // belongs to the existing stock-only top-pagination path.
            if sample == nil { return ordinaryLatestTenRecovery != nil }
        } else {
            sample = registry.visibleAnchor(stamp: capture.nativeStamp, ledger: passiveScrollRemountLedger)
        }
        guard let sample, !sample.isAtPhysicalBottom else { return true }
        let nearTop: Bool
        if let event {
            nearTop = ChatWindowLogic.shouldLoadOlderOnWheel(deltaY: event.scrollingDeltaY,
                offsetY: sample.offsetY, viewportHeight: sample.viewportHeight, hasMore: true, isLoading: false)
        } else {
            nearTop = ChatWindowLogic.shouldLoadOlder(offsetY: sample.offsetY,
                viewportHeight: sample.viewportHeight, hasMore: true, isLoading: false, isFollowing: false)
        }
        guard nearTop, permitsOrdinaryLatestTenRecoveryInput(event),
              let nativeID = passiveLazyPrepend.beginPage() else { return true }
        beginOrdinaryLatestTenRead(capture: capture, nativeID: nativeID,
            recover: ordinaryLatestTenRecovery != nil, startedByWheel: event != nil)
        return true
    }

    /// - Input: an exact same-window visible reading gesture near the top.
    /// - Output: whether it can independently request a fresh long-tail proof.
    /// - What: a still-pending/rejected wheel's continuation or first settle
    ///   never starts another read; ordinary non-recovery paging is unchanged.
    /// - Dependencies: native membership and a genuine user-settled edge.
    private func permitsOrdinaryLatestTenRecoveryInput(_ event: NSEvent?) -> Bool {
        guard var recovery = ordinaryLatestTenRecovery else { return true }
        if let event { return recovery.permitsWheel(phase: event.phase, momentum: event.momentumPhase) }
        let allowed = recovery.permitsSettled()
        if !allowed { ordinaryLatestTenRecovery = recovery }
        return allowed
    }

    /// - Input: the real strict local apply result for this exact pending read.
    /// - Output: retain at most its latest lightweight metadata witness.
    /// - What: keep protection until the same boundary predicate no longer needs
    ///   proof; failed or stale reads cannot replace another publication's witness.
    /// - Dependencies: actual committed apply and the current owner-bound request.
    private func retainOrdinaryLatestTenWitness(_ result: PassiveOrdinaryLatestTenNavigation.ApplyResult, readID: UUID) {
        guard result.applied, ordinaryLatestTenPending?.id == readID else { return }
        let needsMore = PassiveOrdinaryLatestTenNavigation.mayNeedBoundaryProof(
            resident: messageStore.messages, hasOlderRows: messageStore.hasMoreMessages)
        ordinaryLatestTenWitness = needsMore ? result.witness : nil
        ordinaryLatestTenRecovery = nil
    }

    /// - Input: a completed exact read that returned no predecessor page.
    /// - Output: either a proven boundary, a later bootstrap, or a pending explicit recovery.
    /// - What: denial never falls through to stock on this gesture. A long
    ///   previous witness may only be re-proven after separate genuine local input.
    /// - Dependencies: current exact native request and source result.
    private func finishOrdinaryLatestTenReadWithoutPage(beyondBoundary: Bool, residentCount: Int, startedByWheel: Bool) {
        if beyondBoundary || residentCount < 130 {
            ordinaryLatestTenWitness = nil
            ordinaryLatestTenRecovery = nil
        } else {
            ordinaryLatestTenRecovery = .init(failedWheel: startedByWheel)
        }
        if beyondBoundary { loadOlderPage() }
    }

    /// - Input: exact user-owned native page reservation and bounded local capture.
    /// - Output: ordinary metadata-only preflight followed by verified canonical local navigation.
    /// - What: no read-only sheet/row, no hidden payload reread, no automatic
    ///   action. Only a verified resident boundary resumes ordinary beyond-boundary paging.
    /// - Dependencies: exact live scene, source epoch and native pre-apply gate.
    private func beginOrdinaryLatestTenRead(capture: PassiveOrdinaryLatestTenNavigation.Capture, nativeID: UUID,
                                          recover: Bool, startedByWheel: Bool) {
        let readID = UUID()
        ordinaryLatestTenPending = .init(id: readID, nativeID: nativeID, stamp: capture.nativeStamp)
        let runtime = passiveLazyPrepend
        let source = capture.source
        let scope = capture.scope
        let keys = capture.rawKeys
        let start = capture.windowStart
        let witness = capture.witness
        Task { @MainActor in
            let read = Task.detached(priority: .utility) {
                PassiveOrdinaryLatestTenNavigation.prepare(source: source, scope: scope, rawKeys: keys,
                    start: start, witness: witness, recover: recover)
            }
            let result = await withTaskCancellationHandler { await read.value } onCancel: { read.cancel() }
            guard ordinaryLatestTenPending?.id == readID else {
                runtime.finishPage(requestID: nativeID, applied: false)
                return
            }
            defer { if ordinaryLatestTenPending?.id == readID { ordinaryLatestTenPending = nil } }
            guard !Task.isCancelled, ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: false),
                  runtime.hasExactDirectPage(nativeID, armed: false) else {
                runtime.finishPage(requestID: nativeID, applied: false)
                return
            }
            if let result, case let .preceding(receipt) = result.navigation {
                let applied = await PassiveOrdinaryLatestTenNavigation.apply(result, receipt: receipt, capture: capture,
                    store: messageStore, native: runtime, requestID: nativeID, isCurrent: {
                        ordinaryLatestTenPending?.id == readID && ordinaryLatestTenCaptureIsCurrent(capture, allowOwnPaging: $0)
                    })
                retainOrdinaryLatestTenWitness(applied, readID: readID)
            } else {
                // Only the proven resident latest-ten boundary authorizes
                // returning to ordinary paging beyond it. A nil/stale metadata
                // result does not revive this exact user-navigation request.
                let beyondBoundary: Bool
                if let result, case .complete = result.navigation {
                    beyondBoundary = (try? source.isCurrent(opening: result.opening, currentScope: scope)) == true // best-effort: stale epoch denies this request
                } else {
                    beyondBoundary = false
                }
                runtime.finishPage(requestID: nativeID, applied: false)
                ordinaryLatestTenPending = nil
                finishOrdinaryLatestTenReadWithoutPage(beyondBoundary: beyondBoundary,
                    residentCount: keys.count, startedByWheel: startedByWheel)
            }
        }
    }
}
