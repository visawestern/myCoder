import Foundation
import SwiftUI
import MyCoderServices
import MyCoderStorage

/// One lazy scene's exact monotonic recheck. A verified wake is metadata
/// authority for a future fresh structural read only: no trim, scroll, pool
/// release, canonical history or active context operation is performed here.
@MainActor
final class PassiveLazyIdleDeadlineState {
    typealias Observation = PassiveLazyIdleEncounterTracker.Observation
    typealias Ticket = PassiveStructuralIdleDeadline.Ticket

    struct Request {
        let id: UUID
        let observation: Observation
        let source: PassiveVisualHistorySource
        let scope: PassiveVisualHistoryScope
    }

    struct Armed {
        let request: Request
        let opening: PassiveVisualHistorySource.Opening
        let ticket: Ticket
    }

    struct Verified {
        let armed: Armed
        let groups: Set<String>

        var sourceIsCurrent: Bool {
            do { return try armed.request.source.isCurrent(opening: armed.opening, currentScope: armed.request.scope) }
            catch { return false }
        }
    }

    private var reducer = PassiveStructuralIdleDeadline()
    private(set) var request: Request?
    private(set) var armed: Armed?
    private(set) var verified: Verified?
    var preparationTask: Task<Void, Never>?
    private var wakeTask: Task<Void, Never>?

    /// - Input: current tracker observation and actual exact scene source/scope.
    /// - Output: one fresh source-epoch request, or no eligible unchanged observation.
    /// - What: never infer visibility, retry an unchanged failed read, or start
    ///   timing before this exact positive bottom observation's epoch is proved.
    /// - Dependencies: actual native receipt from the tracker and current source identity.
    func prepare(observation: Observation?, source: PassiveVisualHistorySource?,
                 scope: PassiveVisualHistoryScope?) -> Request? {
        guard let observation, observation.mayCheckDeadline, let source, let scope,
              source.sceneID == scope.owner.windowID, scope.owner == observation.visit.display.owner,
              scope.owner.chatID.utf8.elementsEqual(observation.visit.display.owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(observation.visit.display.projectRoot.utf8),
              scope.hydrationVisitID == observation.visit.hydrationVisitID,
              scope.sourceRevision == observation.visit.display.sourceRevision,
              observation.visit.sourceIdentity.map({
                  $0.scope == scope && $0.sourceObjectID == ObjectIdentifier(source)
              }) != false else {
            invalidate()
            return nil
        }
        if let request, request.source === source, request.scope == scope,
           request.observation == observation { return nil }
        invalidate()
        let next = Request(id: UUID(), observation: observation, source: source, scope: scope)
        request = next
        return next
    }

    /// - Input: exact completed source request and fresh current observation/epoch.
    /// - Output: one monotonic ticket due at least 300 seconds later, or nil.
    /// - What: only already encountered and still eligible groups may start
    ///   the existing deadline reducer. The caller must first recheck its
    ///   actual native current publication; no elapsed or screen fact is invented.
    /// - Dependencies: source opening/write stamp and pure structural deadline.
    func arm(_ expected: Request, opening: PassiveVisualHistorySource.Opening,
             current: Observation, now: ContinuousClock.Instant) -> Ticket? {
        guard request?.id == expected.id, armed == nil, verified == nil,
              current == expected.observation, current.mayCheckDeadline, opening.scope == expected.scope,
              opening.interval.generation == current.visit.database.generation,
              epochMatches(source: expected.source, opening: opening, scope: expected.scope) else { return nil }
        let groups = current.eligibleGroups.intersection(current.encounteredGroups)
        guard !groups.isEmpty, current.lastViewedAt.values.allSatisfy({ $0 <= now }) else { return nil }
        reducer.noteEncounter(visit: current.visit.display, observedGroupIDs: groups)
        guard let ticket = reducer.beginIdle(publication: current.publication,
            eligibleGroupIDs: groups, isAtPhysicalBottom: true, now: now) else { return nil }
        armed = .init(request: expected, opening: opening, ticket: ticket)
        return ticket
    }

    /// - Input: one current armed ticket and lightweight panel-local wake signal.
    /// - Output: a single cancellable wake at the original monotonic due instant.
    /// - What: unchanged samples cannot extend or repeat a ticket. No retained
    ///   chat view, payload, or automatic native action is captured.
    /// - Dependencies: exact ticket identity, ContinuousClock and weak scene state.
    func schedule(_ ticket: Ticket, signal: Binding<UUID?>) {
        guard armed?.ticket == ticket, wakeTask == nil, verified == nil else { return }
        wakeTask = Task { @MainActor [weak self] in
            do { try await ContinuousClock().sleep(until: ticket.due) }
            catch { return }
            guard !Task.isCancelled, let self, self.armed?.ticket == ticket, self.verified == nil else { return }
            self.wakeTask = nil
            signal.wrappedValue = ticket.id
        }
    }

    /// - Input: one wake ID, freshly observed exact current native facts and current source identity.
    /// - Output: a once-only verification claim after the real monotonic interval.
    /// - What: movement, lost visibility, protection/source revocation or changed
    ///   epoch deny. Current proof is not permission to hide or release any row.
    /// - Dependencies: exact current observation, source write stamp and reducer.
    func verify(wakeID: UUID, current: Observation?, source: PassiveVisualHistorySource?,
                scope: PassiveVisualHistoryScope?, now: ContinuousClock.Instant) -> Verified? {
        guard let armed, armed.ticket.id == wakeID, verified == nil else { return nil }
        guard let current, current == armed.request.observation, current.mayCheckDeadline,
              let source, source === armed.request.source, scope == armed.request.scope,
              epochMatches(source: source, opening: armed.opening, scope: armed.request.scope) else {
            invalidate()
            return nil
        }
        guard now >= armed.ticket.due else { return nil }
        let groups = current.idleGroups(at: now)
        guard groups == armed.ticket.groupIDs else {
            invalidate()
            return nil
        }
        guard let claimed = reducer.take(ticket: armed.ticket, publication: current.publication,
            eligibleGroupIDs: groups, isAtPhysicalBottom: true, now: now) else { return nil }
        wakeTask?.cancel()
        wakeTask = nil
        let result = Verified(armed: armed, groups: claimed)
        verified = result
        return result
    }

    /// - Input: completed detached source read ID, including a declined read.
    /// - Output: release only that task reference, no later request is touched.
    /// - What: failed unchanged requests do not loop on each native wake.
    /// - Dependencies: exact scene request ID.
    func finishPreparation(id: UUID) {
        guard request?.id == id else { return }
        preparationTask = nil
        if verified != nil { invalidate() }
    }

    /// - Input: actual current source/native invalidation, input or scene disposal.
    /// - Output: no pending preparation/wake/claim.
    /// - What: cancel only this scene's tasks; positively encountered groups
    ///   remain in the separate tracker if that visit still qualifies.
    /// - Dependencies: local request, timer and existing deadline reducer.
    func invalidate() {
        preparationTask?.cancel()
        preparationTask = nil
        wakeTask?.cancel()
        wakeTask = nil
        request = nil
        armed = nil
        verified = nil
        reducer.invalidate()
    }

    /// - Input: actual bound read source, original opening and exact current scope.
    /// - Output: current prepared DB/write epoch match.
    /// - What: an unreadable or stale epoch denies, never falls back to content.
    /// - Dependencies: read-only source stamp validation.
    private func epochMatches(source: PassiveVisualHistorySource,
                              opening: PassiveVisualHistorySource.Opening,
                              scope: PassiveVisualHistoryScope) -> Bool {
        do { return try source.isCurrent(opening: opening, currentScope: scope) }
        catch { return false }
    }
}
