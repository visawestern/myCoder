import Foundation
import MyCoderServices

/// Actual lazy scene encounters for a future idle verification, not a timer,
/// trim or cache authority. No canonical payload, task or native view retained.
@MainActor
final class PassiveLazyIdleEncounterTracker {
    struct SourceIdentity: Equatable {
        let scope: PassiveVisualHistoryScope
        let backendScope: WorkspaceSceneSelectionScope
        let backendVisit: WorkspaceSceneBackendVisit
        let sourceObjectID: ObjectIdentifier
    }

    struct Visit: Equatable {
        let display: PassiveStructuralIdleDeadline.Visit
        let hydrationVisitID: UUID
        let database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority
        let sourceIdentity: SourceIdentity?
    }

    struct Observation: Equatable {
        let visit: Visit
        let publication: PassiveStructuralIdleDeadline.Publication
        let viewport: PassiveLazyViewportReceipt
        let eligibleGroups: Set<String>
        let observedGroups: Set<String>
        let lastViewedAt: [String: ContinuousClock.Instant]
        var encounteredGroups: Set<String> { Set(lastViewedAt.keys) }

        /// - Input: monotonic verification instant and the last real intersections.
        /// - Output: encountered groups past the full idle interval, never an unseen group.
        /// - What: a later intersection with another group cannot age or renew this one.
        /// - Dependencies: the shared display policy and this visit's positive evidence.
        func idleGroups(at now: ContinuousClock.Instant) -> Set<String> {
            eligibleGroups.filter { id in
                guard let viewed = lastViewedAt[id], now >= viewed else { return false }
                return viewed.duration(to: now) >= ChatTurnDisplayPolicy.renderedCacheIdleInterval
            }
        }

        /// Candidate for a future *verification* only. A missing lazy
        /// marker never proves invisibility; native prefix coverage and
        /// fresh storage/protection are still required before any trim.
        var mayCheckDeadline: Bool {
            viewport.isAtPhysicalBottom && viewport.isScrollable && observedGroups.isEmpty
                && !encounteredGroups.intersection(eligibleGroups).isEmpty
        }
    }

    private struct HistoricalBinding: Equatable {
        let publication: PassiveLazyPrependRuntime.Publication
        let lease: PassiveChatRemountLedger.Lease
        let mapping: ChatScrollPrependMapping
        let database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority
        let sourceIdentity: SourceIdentity?
    }

    private var visit: Visit?
    private var lastViewedAt: [String: ContinuousClock.Instant] = [:]
    private var historicalBinding: HistoricalBinding?
    private weak var historicalSource: PassiveVisualHistorySource?
    var historicalEncounterCount: Int { lastViewedAt.count }
    private(set) var interactionID = UUID()
    private(set) var current: Observation?

    /// - Input: actual admitted local input/seek in this scene.
    /// - Output: no current observation; rotate the interaction identity.
    /// - What: retain positively encountered same-visit groups only; input
    ///   can never carry an earlier viewport authority into a later timer.
    /// - Dependencies: exact local interaction UUID.
    func noteInput() {
        interactionID = UUID()
        current = nil
    }

    /// - Input: actual changed publication prior to acknowledgement.
    /// - Output: no current viewport proof from the old body.
    /// - What: previously seen groups remain only for the exact next visit.
    /// - Dependencies: current observation.
    func clearCurrent() { current = nil }

    /// - Input: unknown viewport, changed owner/source or discarded scene.
    /// - Output: no retained visit or encounter evidence.
    /// - What: an offscreen/foreign/stale receipt never becomes an encounter.
    /// - Dependencies: local observation and encounter state.
    func invalidate() {
        if visit != nil || current != nil || !lastViewedAt.isEmpty { interactionID = UUID() }
        visit = nil
        current = nil
        historicalBinding = nil
        historicalSource = nil
        lastViewedAt.removeAll()
    }

    /// - Input: classified empty native intersection in the exact previously witnessed live source/attachment.
    /// - Output: whether only old positive encounters were retained; no current viewport remains.
    /// - What: a new bottom receipt must establish a fresh timer; never invent or renew a prior row's view time.
    /// - Dependencies: exact same publication, actual source, prepared DB, native lease and mapping.
    func preserveHistoricalEncounters(publication: PassiveLazyPrependRuntime.Publication,
                                      database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority,
                                      lease: PassiveChatRemountLedger.Lease, mapping: ChatScrollPrependMapping,
                                      source: PassiveVisualHistorySource?,
                                      sourceIdentity: SourceIdentity?) -> Bool {
        guard let source, let sourceIdentity, historicalSource === source,
              matchesSourceIdentity(source, identity: sourceIdentity, publication: publication), !lastViewedAt.isEmpty,
              historicalBinding == HistoricalBinding(publication: publication, lease: lease, mapping: mapping,
                                                      database: database, sourceIdentity: sourceIdentity) else {
            invalidate()
            return false
        }
        noteInput()
        return true
    }

    /// - Input: actual acknowledged lazy body, initial typed baseline and fresh positive native intersections.
    /// - Output: exact current observation of earlier revealed groups for this scene.
    /// - What: only intersecting real row IDs can record an encounter; no
    ///   never infer a timestamp from missing markers or a complete disclosure.
    /// - Dependencies: exact canonical suffix, native receipt and DB generation.
    func record(window: PassiveChatPresentationWindow, baseline: PassiveChatPresentationWindow,
                publication: PassiveLazyPrependRuntime.Publication, viewport: PassiveLazyViewportReceipt,
                database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority,
                source: PassiveVisualHistorySource? = nil, sourceIdentity: SourceIdentity? = nil,
                now: ContinuousClock.Instant = .now) {
        guard matchesSourceIdentity(source, identity: sourceIdentity, publication: publication),
              window.owner == publication.scope.owner, baseline.owner == publication.scope.owner,
              window.owner.chatID.utf8.elementsEqual(publication.scope.owner.chatID.utf8),
              baseline.owner.chatID.utf8.elementsEqual(publication.scope.owner.chatID.utf8),
              publication.structuralRevision == window.revision,
              publication.stamp.owner == publication.scope.owner,
              publication.stamp.owner.chatID.utf8.elementsEqual(publication.scope.owner.chatID.utf8),
              publication.stamp.projectRoot.utf8.elementsEqual(publication.scope.projectRoot.utf8),
              publication.stamp.hydrationVisitID == publication.scope.hydrationVisitID,
              PassiveLazyPrependRuntime.exact(window.canonicalIDs, baseline.canonicalIDs),
              PassiveLazyPrependRuntime.exact(window.presentedIDs, publication.displayedIDs),
              window.hiddenPrefixCount < baseline.hiddenPrefixCount, viewport.stamp == publication.stamp,
              let nativeScope = viewport.lease.scope, nativeScope.sceneID == publication.scope.owner.windowID,
              nativeScope.chatID.utf8.elementsEqual(publication.scope.owner.chatID.utf8),
              nativeScope.projectRoot.utf8.elementsEqual(publication.scope.projectRoot.utf8),
              !viewport.observedVisibleIDs.isEmpty else {
            invalidate()
            return
        }
        let baselineIDs = Array(baseline.canonicalIDs.prefix(baseline.hiddenPrefixCount))
        let visible = Set(publication.displayedIDs.filter { viewport.observedVisibleIDs.contains(Data($0.utf8)) })
        guard visible.count == viewport.observedVisibleIDs.count,
              let eligible = window.earlierRevealedGroupAnchors(baselineHiddenIDs: baselineIDs), !eligible.isEmpty,
              let observed = window.visibleEarlierGroupAnchors(baselineHiddenIDs: baselineIDs,
                                                                actualVisibleIDs: visible) else {
            invalidate()
            return
        }
        let next = Visit(display: .init(owner: publication.scope.owner, projectRoot: publication.scope.projectRoot,
            sourceRevision: publication.stamp.sourceRevision, attachmentID: viewport.lease.displayGeneration),
            hydrationVisitID: publication.scope.hydrationVisitID, database: database, sourceIdentity: sourceIdentity)
        if visit != next || historicalBinding.map({ $0.mapping != viewport.mapping }) == true
            || (historicalBinding != nil && historicalSource !== source) {
            invalidate()
            visit = next
        }
        historicalBinding = .init(publication: publication, lease: viewport.lease, mapping: viewport.mapping,
                                  database: database, sourceIdentity: sourceIdentity)
        historicalSource = source
        lastViewedAt = lastViewedAt.filter { eligible.contains($0.key) }
        for id in observed.intersection(eligible) {
            lastViewedAt[id] = max(now, lastViewedAt[id] ?? now)
        }
        let body = PassiveStructuralIdleDeadline.Publication(visit: next.display,
            presentationRevision: window.revision, interactionID: interactionID, presentedIDs: publication.displayedIDs)
        current = .init(visit: next, publication: body, viewport: viewport, eligibleGroups: eligible,
                        observedGroups: observed, lastViewedAt: lastViewedAt)
    }

    /// - Input: actual source and exact saved directory/scene/backend visit.
    /// - Output: true only for matching full source identity; legacy source-less tests cannot preserve a gap.
    /// - What: a directory change or backend round trip under the same chat/bridge is a new source visit.
    /// - Dependencies: byte-exact visual/backend scope and existing source object identity.
    private func matchesSourceIdentity(_ source: PassiveVisualHistorySource?, identity: SourceIdentity?,
                                       publication: PassiveLazyPrependRuntime.Publication) -> Bool {
        guard let source, let identity else { return source == nil && identity == nil }
        let scope = identity.scope, backend = identity.backendScope
        return ObjectIdentifier(source) == identity.sourceObjectID && source.sceneID == publication.scope.owner.windowID
            && scope.sessionDirectory.utf8.count <= 4096 && !scope.sessionDirectory.utf8.contains(0)
            && scope == PassiveVisualHistoryScope(owner: publication.scope.owner, projectRoot: publication.scope.projectRoot,
                sessionDirectory: scope.sessionDirectory, hydrationVisitID: publication.scope.hydrationVisitID,
                sourceRevision: publication.stamp.sourceRevision)
            && backend.projectID?.isEmpty == false
            && backend.projectPath?.utf8.elementsEqual(scope.projectRoot.utf8) == true
            && backend.chatID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true
            && backend.chatDirectory?.utf8.elementsEqual(scope.sessionDirectory.utf8) == true
    }
}
