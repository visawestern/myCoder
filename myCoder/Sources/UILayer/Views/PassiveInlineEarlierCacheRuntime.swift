import AppKit
import Foundation
import MyCoderServices
import MyCoderStorage
import Observation

/// Metadata only: absence of an actual intersection never starts a group's
/// clock. Unseen/protected groups and a later genuine re-view remain in memory.
struct PassiveInlineEarlierIdleElapsed {
    private var lastViewedAt: [Data: ContinuousClock.Instant] = [:]

    /// - Input: genuinely encountered and eligible exact earlier group IDs.
    /// - Output: monotonic last-view metadata for this eligible set only.
    /// - What: unseen or retired groups never acquire an elapsed receipt.
    /// - Dependencies: actual native intersection supplied by the scene.
    mutating func record(_ ids: Set<Data>, eligible: Set<Data>, now: ContinuousClock.Instant) {
        lastViewedAt = lastViewedAt.filter { eligible.contains($0.key) }
        for id in ids.intersection(eligible) { lastViewedAt[id] = max(lastViewedAt[id] ?? now, now) }
    }

    /// - Input: exact complete earlier group IDs required by this candidate.
    /// - Output: earliest full elapsed deadline, or nil for an unseen group.
    /// - What: no release or native visibility authority is inferred from time.
    /// - Dependencies: retained same-visit last-view times.
    func due(for ids: Set<Data>) -> ContinuousClock.Instant? {
        guard !ids.isEmpty, ids.allSatisfy({ lastViewedAt[$0] != nil }),
              let latest = ids.compactMap({ lastViewedAt[$0] }).max() else { return nil }
        return latest + ChatTurnDisplayPolicy.renderedCacheIdleInterval
    }
}

/// Read-only inline display idle accounting for genuinely detached derivative
/// caches. Unlike a structural re-hide, it never alters any mounted row,
/// decoded Message, preview page, raw store, logical boundary or scroll offset.
@MainActor
@Observable
final class PassiveInlineEarlierCacheRuntime {
    // The native marker registry admits at most 512 weak entries. A larger
    // page is deliberately ineligible, rather than building its full ID set
    // on every viewport sample or treating a partial prefix as evictable.
    static let maximumObservedInlineRows = 512

    /// - Input: the actual current inline page's entry count.
    /// - Output: whether this whole page fits the bounded native observation budget.
    /// - What: larger or empty pages cannot arm even a partial idle cache claim.
    /// - Dependencies: the native registry's matching 512-entry capacity.
    static func admitsObservationRowCount(_ count: Int) -> Bool {
        (1...maximumObservedInlineRows).contains(count)
    }

    struct Backend: Equatable {
        let scope: WorkspaceSceneSelectionScope
        let visit: WorkspaceSceneBackendVisit
    }

    /// The actual metadata visit's source and prepared SQLite generation.
    /// Equal scene/native stamps alone cannot transfer encounters to a new
    /// source, reopened connection, holder, raw suffix or backend visit.
    @MainActor struct Binding {
        let backend: Backend
        private let holder: WorkspacePassiveVisualHistoryPresentation
        private let source: PassiveVisualHistorySource
        private let bridge: DatabaseBridge
        private let generation: DatabaseStartupReadReceipt
        private let scope: PassiveVisualHistoryScope
        private let stamp: PassiveLazyPrependStamp
        private let keys: [PassiveVisualHistoryResidentKey]
        private let windowStart: Int
        private let includePreviewText: Bool
        private let stateVisit: UUID

        init?(request: PassiveInlineHistoryRequest, backend: Backend, stateVisit: UUID) {
            let capture = request.capture
            guard let generation = capture.bridge.db.startupReadReceipt else { return nil }
            self.backend = backend
            holder = request.holder
            source = capture.source
            bridge = capture.bridge
            self.generation = generation
            scope = capture.scope
            stamp = capture.nativeStamp
            keys = capture.rawKeys
            windowStart = capture.windowStart
            includePreviewText = request.includePreviewText
            self.stateVisit = stateVisit
        }

        /// - Input: actual current request and backend ownership epoch.
        /// - Output: exact original binding, not source similarity.
        /// - What: a database replacement starts a new visit and idle clock.
        /// - Dependencies: live source/bridge identity and prepared generation.
        func matches(_ request: PassiveInlineHistoryRequest, backend: Backend, stateVisit: UUID) -> Bool {
            let capture = request.capture
            return self.backend == backend && holder === request.holder && source === capture.source
                && bridge === capture.bridge && bridge.db.startupReadReceipt == generation
                && scope == capture.scope && stamp == capture.nativeStamp && keys == capture.rawKeys
                && windowStart == capture.windowStart && includePreviewText == request.includePreviewText
                && self.stateVisit == stateVisit
        }
    }

    struct Bottom: Equatable {
        let receipt: PassiveLazyViewportReceipt
        let first: PassiveLazyNativeRowSample
        let lastInput: Date?
    }

    @MainActor struct Context {
        let publication: PassiveLazyPrependRuntime.Publication
        let runtime: PassiveLazyPrependRuntime
        let ledger: PassiveChatRemountLedger
        let handle: PassiveChatScrollHandle
        let preview: PassiveLazyRowRegistry
        let backend: Backend
        let isCurrent: @MainActor () -> Bool

        /// - Input: currently bound exact native ordinary scroll, backend and source.
        /// - Output: positive physical bottom and retained raw viewport start.
        /// - What: no missing marker/follow latch or cross-window permission.
        /// - Dependencies: canonical registry and local native viewport epoch.
        func bottom() -> Bottom? {
            guard isCurrent(), !runtime.hasPendingPage, !handle.isLiveScrolling,
                  runtime.registry.stamp == publication.stamp, publication.structuralRevision == nil,
                  let receipt = runtime.registry.observedViewportReceipt(stamp: publication.stamp,
                      presentedIDs: publication.displayedIDs, ledger: ledger),
                  let first = runtime.registry.visibleAnchor(stamp: publication.stamp, ledger: ledger),
                  receipt.isAtPhysicalBottom, receipt.isScrollable,
                  first.lease == receipt.lease, first.mapping == receipt.mapping,
                  first.isAtPhysicalBottom, first.viewportY <= 0, first.viewportY + first.rowHeight > 0,
                  let lead = publication.displayedIDs.firstIndex(where: { $0.utf8.elementsEqual(first.rowID.utf8) }),
                  lead >= 2,
                  let origin = PassiveLazyPrependScrollOrigin(handle: handle, mapping: first.mapping),
                  origin.hasNoLiveStock(boundHandle: handle) else { return nil }
            return .init(receipt: receipt, first: first, lastInput: handle.lastUserScrollAt)
        }
    }

    struct Receipt {
        let id: UUID
        let pageID: UUID
        let scope: PassiveVisualHistoryScope
        let previewStamp: PassiveLazyPrependStamp
        let targetIDs: [String]
        let bottom: Bottom
        let backend: Backend
        let context: Context
    }

    private struct Visit: Equatable {
        let scope: PassiveVisualHistoryScope
        let nativeStamp: PassiveLazyPrependStamp
        let previewStamp: PassiveLazyPrependStamp
        let lease: PassiveChatRemountLedger.Lease
        let backend: Backend
    }

    private struct Groups {
        let pageID: UUID
        let anchors: Set<Data>
        let targetIDs: [String]
        let markerIDs: [String]
        let groupByMarker: [Data: Data]

        /// - Input: current real transferred continuous preview.
        /// - Output: exact complete earlier groups and real native marker mapping.
        /// - What: no unanchored, active/unfinished, incomplete or last-ten group.
        /// - Dependencies: stored ordinals, byte-exact row and preview identities.
        @MainActor init?(_ page: PassiveInlineHistoryPresentation) {
            guard page.contentAuthorized, page.unreadPrefixCount == 0,
                  let first = page.entries.first, first.row.role == .user,
                  let boundary = page.entries.firstIndex(where: { $0.key.index >= 0 }),
                  boundary > 0, first.key.index == -boundary,
                  page.entries[boundary].key.index == 0, page.entries[boundary].row.role == .user,
                  page.entries.count - boundary < page.logicalRowCount else { return nil }
            var allIDs = Set<Data>()
            for (offset, entry) in page.entries.enumerated() {
                let id = Data(entry.row.messageID.utf8)
                guard !id.isEmpty, entry.key.index == offset - boundary, entry.row.index == entry.key.index,
                      entry.row.receipt.index == entry.key.index, entry.key.messageID == id,
                      allIDs.insert(id).inserted else { return nil }
            }
            let earlier = page.entries.prefix(boundary)
            guard earlier.allSatisfy({ !$0.row.persistedIsStreaming
                && ($0.row.role == .user || $0.row.persistedIsFinished) }) else { return nil }
            var lookup: [Data: Data] = [:]
            var anchor: Data?
            var groupIDs = Set<Data>()
            for entry in earlier {
                if entry.row.role == .user {
                    anchor = entry.key.messageID
                    groupIDs.insert(entry.key.messageID)
                }
                guard let anchor else { return nil }
                lookup[Data(entry.nativeID.utf8)] = anchor
            }
            let targets = earlier.map(\.row.messageID)
            guard !groupIDs.isEmpty, Set(targets).count == targets.count else { return nil }
            pageID = page.id
            anchors = groupIDs
            targetIDs = targets
            markerIDs = page.entries.map(\.nativeID)
            groupByMarker = lookup
        }
    }

    private struct Ticket: Equatable {
        let id: UUID
        let pageID: UUID
        let visit: Visit
        let before: Bottom
        let encounterDue: ContinuousClock.Instant
        let due: ContinuousClock.Instant
    }

    @ObservationIgnored private var visit: Visit?
    @ObservationIgnored private var groups: Groups?
    @ObservationIgnored private var elapsed = PassiveInlineEarlierIdleElapsed()
    @ObservationIgnored private var armed: Ticket?
    @ObservationIgnored private var consumed: Ticket?
    @ObservationIgnored private var timer: Task<Void, Never>?
    let returns = PassiveLazyIdleReturnSubscription()
    private(set) var wakeID: UUID?

    /// - Input: current same-scene page and actual native geometry notification.
    /// - Output: only positive older-group encounters and one stationary deadline.
    /// - What: no per-row payload reads. Unknown visibility or changed native
    ///   geometry invalidates old time; only a genuine actual old text row counts.
    /// - Dependencies: exact backend visit, current source and native registries.
    func observe(page: PassiveInlineHistoryPresentation, context: Context, now: ContinuousClock.Instant = .now) {
        guard Self.admitsObservationRowCount(page.entries.count),
              context.isCurrent(), page.contentAuthorized, page.nativeStamp == context.publication.stamp,
              context.preview.stamp == page.previewStamp, let lease = context.ledger.activeLease,
              let scalar = context.ledger.currentLazyViewport(lease: lease), scalar.sample.isWindowVisibleOnScreen else {
            resetVisit()
            return
        }
        let nextVisit = Visit(scope: page.scope, nativeStamp: page.nativeStamp, previewStamp: page.previewStamp,
                              lease: lease, backend: context.backend)
        if visit != nextVisit {
            resetVisit()
            visit = nextVisit
        }
        if groups?.pageID != page.id {
            disarm()
            groups = Groups(page)
            consumed = nil
        }
        guard let groups else { return }
        if let visible = context.preview.observedViewportReceipt(stamp: page.previewStamp, presentedIDs: groups.markerIDs,
            ledger: context.ledger), visible.lease == lease {
            elapsed.record(Set(visible.observedVisibleIDs.compactMap { groups.groupByMarker[$0] }),
                           eligible: groups.anchors, now: now)
        } else {
            elapsed.record([], eligible: groups.anchors, now: now)
        }
        guard let before = context.bottom(), before.receipt.lease == lease,
              let due = elapsed.due(for: groups.anchors) else {
            disarm()
            returns.cancel()
            return
        }
        if let old = armed, old.pageID == page.id, old.visit == nextVisit, old.before == before, old.encounterDue == due { return }
        if let old = consumed, old.pageID == page.id, old.visit == nextVisit, old.before == before, old.encounterDue == due { return }
        disarm()
        returns.cancel()
        let deadline = max(due, now + ChatTurnDisplayPolicy.renderedCacheIdleInterval)
        let ticket = Ticket(id: UUID(), pageID: page.id, visit: nextVisit, before: before,
                            encounterDue: due, due: deadline)
        armed = ticket
        timer = Task { @MainActor [weak self] in
            do { try await ContinuousClock().sleep(until: ticket.due) } catch { return }
            guard let self, !Task.isCancelled, self.armed == ticket else { return }
            self.timer = nil
            self.wakeID = ticket.id
        }
    }

    /// - Input: exact fired ticket and current live native/source binding.
    /// - Output: a candidate receipt for exact genuinely detached cache rows, or nil.
    /// - What: no logical deletion or geometry change; at most one claim per
    ///   unchanged ticket. Caller must recheck actual native detached returns.
    /// - Dependencies: same A01 backend visit, stationary visible bottom, elapsed positive groups.
    func take(wake: UUID, page: PassiveInlineHistoryPresentation, context: Context) -> Receipt? {
        guard let ticket = armed, ticket.id == wake else { return nil }
        disarm()
        consumed = ticket
        guard Self.admitsObservationRowCount(page.entries.count),
              ticket.pageID == page.id, visit == ticket.visit, ticket.visit.backend == context.backend,
              page.scope == ticket.visit.scope, page.nativeStamp == ticket.visit.nativeStamp,
              page.previewStamp == ticket.visit.previewStamp, page.contentAuthorized,
              let groups, groups.pageID == page.id, let due = elapsed.due(for: groups.anchors),
              due == ticket.encounterDue, ContinuousClock.now >= ticket.due, context.bottom() == ticket.before
              else { return nil }
        return .init(id: ticket.id, pageID: page.id, scope: page.scope, previewStamp: page.previewStamp,
                     targetIDs: groups.targetIDs, bottom: ticket.before, backend: context.backend, context: context)
    }

    /// - Input: original exact consumed cache claim.
    /// - Output: whether this same scene continues to own it, without new geometry inference.
    /// - What: genuine local input, owner/visit change, or a new ticket revoke late native returns.
    /// - Dependencies: private consumed ticket and original backend/page identity.
    func stillOwns(_ receipt: Receipt) -> Bool {
        guard let consumed, consumed.id == receipt.id, consumed.pageID == receipt.pageID,
              visit == consumed.visit, receipt.backend == consumed.visit.backend else { return false }
        return receipt.context.isCurrent() && receipt.context.bottom() == receipt.bottom
    }

    /// - Input: genuine local reader activity in the current visit.
    /// - Output: no armed timer or late-return authority for the old input.
    /// - What: retain only same-visit encounter metadata; no body/cache mutation.
    /// - Dependencies: exact scoped subscription and deadline.
    func noteInput() {
        returns.cancel()
        disarm()
        consumed = nil
    }

    /// - Input: retired, unknown or changed scene/source/read visit.
    /// - Output: empty elapsed evidence and no pending expiration.
    /// - What: no old native or source receipt survives the change.
    /// - Dependencies: visit-local encounter metadata and cancellation.
    func resetVisit() {
        noteInput()
        visit = nil
        groups = nil
        elapsed = .init()
    }

    /// - Input: the current scene's optional timer/request.
    /// - Output: no remaining armed claim or scheduled wake.
    /// - What: cancel only this runtime's timer without touching any row.
    /// - Dependencies: task cancellation and exact ticket state.
    private func disarm() {
        timer?.cancel()
        timer = nil
        armed = nil
    }
}
