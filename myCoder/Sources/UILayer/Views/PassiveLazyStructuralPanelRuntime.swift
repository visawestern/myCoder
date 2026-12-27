import AppKit
import Foundation
import MyCoderServices
import MyCoderStorage

/// The optional resident lazy presentation owns only IDs, exact read provenance,
/// and one pending native UI transaction. Ordinary storage/provider/actions stay
/// in their original owners; missing evidence always renders the canonical feed.
@MainActor
package final class PassiveLazyStructuralPanelRuntime {
    package typealias Scope = PassiveLazyPrependRuntime.Scope
    package typealias Publication = PassiveLazyPrependRuntime.Publication

    package final class Candidate {
        let window: PassiveChatPresentationWindow
        let sourceRevision: UUID
        let scope: Scope
        let rawIDs: [String]
        let hiddenRawIDs: [String]
        weak var bridge: DatabaseBridge?
        let generation: DatabaseStartupReadReceipt
        // The general loader's loadedSessionID is not republished for cache hits.
        var revalidatedCachedTail = false

        init(window: PassiveChatPresentationWindow, sourceRevision: UUID, scope: Scope, rawIDs: [String],
             hiddenRawIDs: [String], bridge: DatabaseBridge, generation: DatabaseStartupReadReceipt) {
            self.window = window
            self.sourceRevision = sourceRevision
            self.scope = scope
            self.rawIDs = rawIDs
            self.hiddenRawIDs = hiddenRawIDs
            self.bridge = bridge
            self.generation = generation
        }
    }

    package struct Navigation {
        let pending: PassiveStructuralPanelRuntime.PendingNavigation
        let fullWindow: PassiveChatPresentationWindow
        var published: Publication?
    }

    package var candidate: Candidate?
    package var window: PassiveChatPresentationWindow?
    package var desired: Publication?
    package var acknowledged: Publication?
    package let trim = PassiveLazyResidentTailTrim()
    let idleObservation = PassiveLazyIdleEncounterTracker()
    let idleDeadline = PassiveLazyIdleDeadlineState()
    var idleRehide: PassiveLazyIdleRehideHandoff?
    var acknowledgedIdleRelease: PassiveLazyIdleDerivativeRelease?
    let idleReturnSubscription = PassiveLazyIdleReturnSubscription()
    var idleReleaseInteractionID = UUID()
    package var trimID: UUID?
    package var trimIssued = false
    package var reveal: PassiveLazyPrependRuntime.ResidentReveal?
    package var revealIssued = false
    var revealCorrectionCancelled = false
    package var previousRevealWindow: PassiveChatPresentationWindow?
    package var navigation: Navigation?
    package var observation: UUID?
    package var observedStamp: PassiveLazyPrependStamp?
    package var timeout: Task<Void, Never>?
    var settleTask: Task<Void, Never>?
    var olderIntent = PassiveResidentOlderIntent()
    package var postReadAttemptScope: Scope?
    package var postReadID: UUID?
    package var postReadTask: Task<Void, Never>?

    package init() {}

    package var hasPendingRead: Bool { postReadTask != nil }
    package var hasState: Bool { candidate != nil || window != nil || navigation != nil }
    package var hasHiddenRows: Bool { window?.hasHiddenCanonicalRows == true }
    package var isTransitionPending: Bool { trimID != nil || reveal != nil }

    /// The prospective partially revealed body may install its callback
    /// before acknowledgement so a later native ack needs no extra SwiftUI
    /// rebuild. This flag never admits an observation on its own.
    var mayObserveIdleGeometry: Bool {
        guard let candidate, let window else { return false }
        return window.hiddenPrefixCount < candidate.window.hiddenPrefixCount
    }

    /// Only an actually acknowledged, partially revealed original resident
    /// suffix can supply lazy idle encounters. Ordinary lazy scrolling stays
    /// on its old route and does not scan the native marker registry here.
    var hasRevealedIdleRows: Bool {
        guard mayObserveIdleGeometry, let window, let acknowledged, desired == acknowledged,
              !isTransitionPending, navigation == nil, !hasPendingRead,
              acknowledged.structuralRevision == window.revision else { return false }
        return true
    }

    /// - Input: actual owner-local native geometry wake for this committed scene.
    /// - Output: current positive group observation or invalidated state.
    /// - What: caller first revalidates current AppState/store/protection;
    ///   here require the actual acknowledged body, exact candidate/bridge
    ///   generation and fresh visible-window row intersections. No timer.
    /// - Dependencies: precise current native receipt and original structural baseline.
    func observeIdleViewport(native: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger,
                             source: PassiveVisualHistorySource? = nil, sourceIdentity: PassiveLazyIdleEncounterTracker.SourceIdentity? = nil) {
        guard mayObserveIdleGeometry else {
            idleObservation.invalidate()
            idleDeadline.invalidate()
            return
        }
        guard hasRevealedIdleRows else {
            idleObservation.clearCurrent()
            idleDeadline.invalidate()
            return
        }
        guard let candidate, let window, let publication = acknowledged,
              publication.scope == candidate.scope, publication.stamp.sourceRevision == candidate.sourceRevision,
              Self.exact(publication.rawIDs, candidate.rawIDs),
              let bridge = candidate.bridge,
              let database = PassiveStructuralPanelRuntime.IdleDatabaseAuthority(bridge: bridge),
              database.generation == candidate.generation else {
            invalidateIdleEncounter(reason: "source")
            return
        }
        switch native.registry.idleViewportRead(stamp: publication.stamp,
                                                presentedIDs: publication.displayedIDs, ledger: ledger) {
        case .observed(let viewport):
            let interaction = idleObservation.interactionID
            idleObservation.record(window: window, baseline: candidate.window, publication: publication,
                                   viewport: viewport, database: database, source: source, sourceIdentity: sourceIdentity)
            reconcileIdleEncounterRecord(previousInteractionID: interaction)
        case .noRows(let lease, let mapping):
            suspendIdleEncounterForMarkerGap(publication: publication, database: database,
                                             lease: lease, mapping: mapping, source: source, sourceIdentity: sourceIdentity)
        case .invalid:
            invalidateIdleEncounter(reason: "native-invalid")
        }
    }

    /// - Input: previous tracker interaction before an actual positive receipt was recorded.
    /// - Output: revoke stale late release and deadline authority if that visit changed or the record failed.
    /// - What: unchanged positive geometry leaves an exact existing ticket intact; no new release is authorized.
    /// - Dependencies: current local tracker and existing release/deadline state.
    func reconcileIdleEncounterRecord(previousInteractionID: UUID) {
        guard idleObservation.current != nil, idleObservation.interactionID == previousInteractionID else {
            revokeIdleRelease()
            idleDeadline.invalidate()
            return
        }
        if let previous = idleDeadline.request, idleObservation.current != previous.observation {
            idleDeadline.invalidate()
        }
    }

    /// - Input: classified same-visible-attachment marker gap after current source validation.
    /// - Output: cancel all previous timer/release authority; retain historical encounters only on exact identity.
    /// - What: never a viewport observation, hide or release; next positive bottom starts the full fresh interval.
    /// - Dependencies: exact prior publication/source/native mapping and current release/timer state.
    func suspendIdleEncounterForMarkerGap(publication: Publication,
                                         database: PassiveStructuralPanelRuntime.IdleDatabaseAuthority,
                                         lease: PassiveChatRemountLedger.Lease, mapping: ChatScrollPrependMapping,
                                         source: PassiveVisualHistorySource?, sourceIdentity: PassiveLazyIdleEncounterTracker.SourceIdentity?) {
        let count = idleObservation.historicalEncounterCount
        let preserved = idleObservation.preserveHistoricalEncounters(publication: publication, database: database,
                                                                      lease: lease, mapping: mapping, source: source,
                                                                      sourceIdentity: sourceIdentity)
        revokeIdleRelease()
        idleDeadline.invalidate()
        traceIdleEncounterInterruption(preserved ? "row-gap" : "row-gap-identity", before: count)
    }

    /// - Input: missing or changed owner/native/source authority. - Output: no retained encounter or timer/release.
    /// - What: bad identity cannot become a temporary row gap. - Dependencies: current local runtime.
    func invalidateIdleEncounter(reason: String) {
        let count = idleObservation.historicalEncounterCount
        idleObservation.invalidate()
        idleDeadline.invalidate()
        revokeIdleRelease()
        traceIdleEncounterInterruption(reason, before: count)
    }

    /// - Input: fixed reason and prior encounter count. - Output: optional anonymous QA interruption trace.
    /// - What: no row, source, path, or user data. - Dependencies: current scene's opt-in trace only.
    private func traceIdleEncounterInterruption(_ reason: String, before: Int) {
        #if DEBUG
        guard before > 0, ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1" else { return }
        let line = "[P01 idle-observation] reason=\(reason) before=\(before) kept=\(idleObservation.historicalEncounterCount)\n"
        FileHandle.standardError.write(Data(line.utf8))
        #endif
    }

    /// - Input: actual local reading input/seek. - Output: revoke present idle observation.
    /// - What: no scroll command or operational mutation. - Dependencies: local interaction identity.
    func noteIdleInput() {
        revokeIdleRelease()
        idleObservation.noteInput()
        idleDeadline.invalidate()
    }

    /// - Input: typed data-only same-read window and immutable current raw/owner/database provenance.
    /// - Output: one private candidate, never a displayed subset or native bottom claim.
    /// - What: keep the ordinary first body canonical; await real owner-local native geometry.
    /// - Dependencies: verified resident structural coverage and current bridge generation.
    package func installCandidate(window: PassiveChatPresentationWindow, sourceRevision: UUID, scope: Scope,
                                  rawIDs: [String], hiddenRawIDs: [String], bridge: DatabaseBridge,
                                  generation: DatabaseStartupReadReceipt) -> Bool {
        guard !hasState, window.owner == scope.owner, window.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              window.hasHiddenCanonicalRows, rawIDs.count <= 250, !rawIDs.isEmpty, !hiddenRawIDs.isEmpty,
              bridge.db.startupReadReceipt == generation else { return false }
        candidate = Candidate(window: window, sourceRevision: sourceRevision, scope: scope, rawIDs: rawIDs,
                              hiddenRawIDs: hiddenRawIDs, bridge: bridge, generation: generation)
        return true
    }

    /// - Input: actual ordinary lazy publication and current typed candidate if any.
    /// - Output: exact current publication recorded or mismatch rejected.
    /// - What: a full ordinary body is also a possible post-settle read source, not hidden authority.
    /// - Dependencies: exact owner/source/raw ID match and actual body stamp.
    package func recordPublication(_ publication: Publication?) -> Bool {
        if desired?.stamp != publication?.stamp {
            if idleRehide == nil { revokeIdleRelease() }
            idleObservation.clearCurrent()
            idleDeadline.invalidate()
        }
        guard let publication else {
            desired = nil
            return false
        }
        if let candidate {
            guard publication.scope == candidate.scope,
                  publication.stamp.sourceRevision == candidate.sourceRevision,
                  Self.exact(publication.rawIDs, candidate.rawIDs) else { return false }
        } else if publication.structuralRevision != nil { return false }
        desired = publication
        return true
    }

    /// - Input: validated live candidate and current real native marker at physical bottom.
    /// - Output: one provisional typed suffix reservation or nil.
    /// - What: require retained row to cover viewport start plus two retained lead-in rows.
    /// - Dependencies: actual ordinary canonical publication and exact trim controller.
    package func beginTrim(native: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger) -> UUID? {
        guard let candidate, window == nil, navigation == nil, !isTransitionPending,
              let old = desired, old.structuralRevision == nil,
              Self.exact(old.displayedIDs, candidate.window.canonicalIDs),
              let first = native.registry.visibleAnchor(stamp: old.stamp, ledger: ledger), first.isAtPhysicalBottom,
              first.maxOffsetY >= 1 / first.scale, first.viewportY <= 0, first.viewportY + first.rowHeight > 0,
              let lead = candidate.window.presentedIDs.firstIndex(where: { $0.utf8.elementsEqual(first.rowID.utf8) }),
              lead >= 2,
              let id = trim.arm(window: candidate.window, old: old, registry: native.registry, ledger: ledger) else { return nil }
        clearObservation(native: native)
        window = candidate.window
        trimID = id
        acknowledged = old
        trimIssued = false
        return id
    }

    /// - Input: exact first proposed body before its IDs are published.
    /// - Output: current local reservation admitted or vetoed; no native scroll.
    /// - What: one physical pixel invalidates provisional layout authority.
    /// - Dependencies: old real marker, same source and current typed window.
    package func prepareBody(native: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger) -> Bool {
        if let handoff = idleRehide {
            guard handoff.reservationID == trimID, window?.revision == handoff.target.revision,
                  handoff.interactionID == idleReleaseInteractionID, handoff.sourceIsCurrent,
                  trimIssued || handoff.admitsOld(publication: handoff.old, native: native, ledger: ledger)
                  else { return false }
        }
        if let trimID, !trimIssued {
            guard let previous = acknowledged ?? desired,
                  trim.mayPublish(id: trimID, old: previous, registry: native.registry, ledger: ledger) else { return false }
            trimIssued = true
        }
        if let reveal, !revealIssued {
            guard native.mayPublishResidentReveal(reveal) else { return false }
            revealIssued = true
        }
        return true
    }

    /// - Input: actual published shorter body and fresh local marker. - Output: real trim result.
    /// - What: only confirmed local native bottom becomes acknowledged shortened presentation.
    /// - Dependencies: exact pending trim, current publication and scoped registry.
    package func acknowledgeTrim(publication: Publication, native: PassiveLazyPrependRuntime,
                                 ledger: PassiveChatRemountLedger) -> PassiveLazyResidentTailTrim.Outcome {
        guard let id = trimID, trimIssued, let window, desired == publication,
              publication.structuralRevision == window.revision else { return .rejected }
        let outcome: PassiveLazyResidentTailTrim.Outcome
        if let handoff = idleRehide {
            outcome = acknowledgeIdleRehide(handoff, publication: publication, native: native, ledger: ledger)
        } else {
            outcome = trim.acknowledge(id: id, new: publication, registry: native.registry, ledger: ledger)
        }
        if outcome == .confirmed {
            idleRehide = nil
            trimID = nil
            trimIssued = false
            acknowledged = publication
            clearObservation(native: native)
            timeout?.cancel()
            timeout = nil
        }
        return outcome
    }

    /// - Input: original explicit target/intent and current interaction ticket.
    /// - Output: one exact full-canonical native publication handoff, or nil.
    /// - What: preserve the original explicit plan and commit all resident rows; no native navigation command yet.
    /// - Dependencies: typed hidden resident window and exact local cancellation.
    package func beginNavigation(targetID: String, intent: PassiveStructuralPanelRuntime.NavigationIntent,
                                 interactionID: UUID, native: PassiveLazyPrependRuntime) -> Navigation? {
        guard var window, window.hasHiddenCanonicalRows,
              window.canonicalIDs.contains(where: { $0.utf8.elementsEqual(targetID.utf8) }),
              let first = window.canonicalIDs.first,
              case .reveal(let plan) = window.planExplicitTarget(first, owner: window.owner, revision: window.revision),
              window.commit(plan), !window.hasHiddenCanonicalRows,
              let ticket = window.navigationTicket(targetID: targetID) else { return nil }
        revokeIdleRelease()
        idleRehide = nil
        idleObservation.invalidate()
        idleDeadline.invalidate()
        if let trimID { trim.cancel(id: trimID) }
        if let reveal { native.cancelResidentReveal(requestID: reveal.requestID) }
        clearObservation(native: native)
        timeout?.cancel()
        trimID = nil
        trimIssued = false
        reveal = nil
        revealIssued = false
        revealCorrectionCancelled = false
        previousRevealWindow = nil
        self.window = nil
        acknowledged = nil
        let next = Navigation(pending: .init(authority: .init(ticket: ticket, interactionID: interactionID),
                                             intent: intent), fullWindow: window)
        navigation = next
        return next
    }

    /// - Input: actual current full canonical body and same local native marker.
    /// - Output: exactly one original explicit UI intent or nil before native acknowledgement.
    /// - What: target need not already materialize; prove the actual current full body instead.
    /// - Dependencies: exact pending navigation and local marker registry, not a source guess.
    package func acknowledgeNavigation(publication: Publication, native: PassiveLazyPrependRuntime,
                                       ledger: PassiveChatRemountLedger) -> PassiveStructuralPanelRuntime.PendingNavigation? {
        guard var navigation, desired == publication, navigation.published == nil, publication.structuralRevision == nil,
              Self.exact(publication.displayedIDs, navigation.fullWindow.canonicalIDs),
              let local = native.registry.visibleAnchor(stamp: publication.stamp, ledger: ledger),
              publication.displayedIDs.contains(where: { $0.utf8.elementsEqual(local.rowID.utf8) }) else { return nil }
        navigation.published = publication
        self.navigation = navigation
        clearObservation(native: native)
        timeout?.cancel()
        timeout = nil
        return navigation.pending
    }

    /// - Input: original delayed UI navigation authority and current interaction ticket.
    /// - Output: true only for the same acknowledged full resident body.
    /// - What: no later target callback is authorized after input/source/owner retirement.
    /// - Dependencies: original typed ticket and exact native publication.
    package func navigationStillPublished(_ authority: PassiveStructuralPanelRuntime.NavigationAuthority,
                                          interactionID: UUID) -> Bool {
        guard let navigation, let publication = navigation.published,
              navigation.pending.authority.ticket == authority.ticket,
              navigation.pending.authority.interactionID == authority.interactionID,
              interactionID == authority.interactionID, desired == publication else { return false }
        return navigation.fullWindow.mayNavigate(authority.ticket, publishedOwner: publication.scope.owner,
            publishedRevision: navigation.fullWindow.revision, publishedIDs: publication.displayedIDs)
    }

    /// - Input: actual current panel/source owner, current native input window and local mount lease.
    /// - Output: same local native input scroll or nil, even before a read/candidate exists.
    /// - What: a stale hydration/scene/source cannot mark another panel interacted. No global bridge authority.
    /// - Dependencies: exact desired/candidate scope, current owner and the weak local remount mapping.
    package func localInputScroll(currentScope: PassiveStructuralPanelRuntime.Scope?, currentChatID: String?,
                                  currentRoot: String, currentVisit: UUID, ledger: PassiveChatRemountLedger,
                                  eventWindow: NSWindow?) -> NSScrollView? {
        guard let scope = candidate?.scope ?? desired?.scope, let currentScope,
              hasState || hasPendingRead || postReadAttemptScope != scope,
              currentScope.owner == scope.owner,
              currentScope.owner.chatID.utf8.elementsEqual(scope.owner.chatID.utf8),
              currentScope.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8),
              currentScope.hydrationVisitID == scope.hydrationVisitID,
              currentChatID?.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              currentRoot.utf8.elementsEqual(scope.projectRoot.utf8), currentVisit == scope.hydrationVisitID,
              let lease = ledger.activeLease, lease.scope?.sceneID == scope.owner.windowID,
              lease.scope?.chatID.utf8.elementsEqual(scope.owner.chatID.utf8) == true,
              lease.scope?.projectRoot.utf8.elementsEqual(scope.projectRoot.utf8) == true,
              let scroll = ledger.currentLazyNativeScroll(lease: lease),
              let window = scroll.window, eventWindow === window else { return nil }
        return scroll
    }

    /// - Input: exact current native runtime; - Output: clear only this optional observation.
    /// - What: never cancel an unrelated ordinary page observation. - Dependencies: registry UUID.
    package func clearObservation(native: PassiveLazyPrependRuntime) {
        if let observation { native.registry.clearObservation(observation) }
        observation = nil
        observedStamp = nil
    }

    /// - Input: current native runtime; - Output: full canonical presentation is available again.
    /// - What: retire own IDs/tasks/observation, no scrolling or other active data mutation.
    /// - Dependencies: exact trim and resident reveal request IDs.
    package func discard(native: PassiveLazyPrependRuntime) {
        settleTask?.cancel()
        settleTask = nil
        olderIntent = .init()
        revokeIdleRelease()
        idleRehide = nil
        idleObservation.invalidate()
        idleDeadline.invalidate()
        if let trimID { trim.cancel(id: trimID) }
        if let reveal { native.cancelResidentReveal(requestID: reveal.requestID) }
        clearObservation(native: native)
        timeout?.cancel()
        timeout = nil
        postReadTask?.cancel()
        postReadTask = nil
        postReadID = nil
        // Retain attempted owner/source identity: no repeated read in this visit.
        candidate = nil
        window = nil
        desired = nil
        acknowledged = nil
        trimID = nil
        trimIssued = false
        reveal = nil
        revealIssued = false
        revealCorrectionCancelled = false
        previousRevealWindow = nil
        navigation = nil
    }

    /// - Input: ordered persisted IDs; - Output: byte-exact equality.
    /// - What: reject Unicode canonical aliases. - Dependencies: UTF-8.
    package static func exact(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf8.elementsEqual($0.1.utf8) }
    }
}
