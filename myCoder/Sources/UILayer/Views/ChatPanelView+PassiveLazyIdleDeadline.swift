import SwiftUI
import MyCoderCore
import MyCoderStorage
import MyCoderServices

/// Scene-local lazy idle scheduling. Wake verification is intentionally
/// isolated from native re-hide, cache release and all operational chat paths.
extension ChatPanelView {
    /// - Input: current actual positive lazy encounter from this scene.
    /// - Output: exact bound local source and its current saved route/visit.
    /// - What: no fallback to a global database, guessed directory or active
    ///   tool route. Caller must also refresh actual native/store protections.
    /// - Dependencies: scene history presentation owner and exact current scope.
    private func lazyIdleSource(for observation: PassiveLazyIdleEncounterTracker.Observation)
        -> (source: PassiveVisualHistorySource, scope: PassiveVisualHistoryScope)? {
        let runtime = passiveLazyStructural
        guard runtime.idleObservation.current == observation, observation.mayCheckDeadline,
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
            state.schedule(ticket, signal: $passiveLazyIdleWakeID)
        }
    }

    /// - Input: one existing scene-local monotonic deadline wake ID.
    /// - Output: at most one verified current metadata claim, or no change.
    /// - What: independently refresh actual positive native/store/protection
    ///   and source epoch; no native re-hide, scroll, release or raw mutation.
    /// - Dependencies: exact pending deadline, current bound source and actual viewport.
    package func handleLazyIdleWake(_ wakeID: UUID) {
        let runtime = passiveLazyStructural, state = passiveLazyStructural.idleDeadline
        guard state.armed?.ticket.id == wakeID else { return }
        refreshLazyIdleObservation()
        let current = runtime.idleObservation.current
        let exact = current.flatMap { lazyIdleSource(for: $0) }
        _ = state.verify(wakeID: wakeID, current: current, source: exact?.source,
                         scope: exact?.scope, now: ContinuousClock().now)
    }
}
