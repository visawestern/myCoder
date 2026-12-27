import SwiftUI
import AppKit
import MyCoderCore
import MyCoderServices
import MyCoderStorage

extension ChatPanelView {
    /// - Input: actual current lazy scene's native geometry transition.
    /// - Output: a fresh positive idle encounter observation or no authority.
    /// - What: only a real acknowledged partial resident reveal participates;
    ///   existing current store/owner/protection facts and visible native
    ///   intersections are mandatory. No timer, cache release or scroll.
    /// - Dependencies: same-read lazy candidate and local native registry.
    package func sampleLazyIdleViewport() {
        let runtime = passiveLazyStructural
        if runtime.revealCorrectionCancelled {
            guard lazyStructuralStillCurrent(), let publication = runtime.desired,
                  runtime.acknowledgeRetainedReveal(publication: publication, native: passiveLazyPrepend,
                                                    ledger: passiveScrollRemountLedger) else { return }
            #if DEBUG
            traceLazyVisit("reveal-retained-ack")
            #endif
        }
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
        guard lazyStructuralStillCurrent(), let candidate = runtime.candidate, let bridge = candidate.bridge,
              let selected = appState.selectedSession, let workspace = appState.selectedWorkspace,
              workspace.path.utf8.elementsEqual(candidate.scope.projectRoot.utf8),
              passiveScrollSceneID == candidate.scope.owner.windowID,
              let source = workspacePassiveVisualHistory?.source(sceneID: passiveScrollSceneID, bridge: bridge) else {
            runtime.invalidateIdleEncounter(reason: "source")
            return
        }
        let scope = PassiveVisualHistoryScope(owner: candidate.scope.owner, projectRoot: workspace.path,
            sessionDirectory: selected.directory, hydrationVisitID: candidate.scope.hydrationVisitID,
            sourceRevision: candidate.sourceRevision)
        let identity = PassiveLazyIdleEncounterTracker.SourceIdentity(scope: scope,
            backendScope: appState.workspaceSceneBackendSelection.scope, backendVisit: appState.workspaceSceneBackendVisit,
            sourceObjectID: ObjectIdentifier(source))
        runtime.observeIdleViewport(native: passiveLazyPrepend, ledger: passiveScrollRemountLedger,
                                    source: source, sourceIdentity: identity)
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
            sampleLazyIdleViewport()
            if passiveLazyStructural.window != nil {
                scheduleResidentSettle(towardOlder: nil)
            } else {
                _ = requestOrdinaryLatestTenPage()
            }
        }
    }
}
