import Foundation
import AppKit
import SwiftUI
import MyCoderServices

/// One lazy runtime's exact currently published visual membership. A cached
/// SwiftUI shell may live longer than its logical row. A visit with an old
/// stamp remains explicitly denied rather than becoming an ordinary leaf.
@MainActor
final class PassiveLazyOwnedTextPublication {
    struct Visit: Sendable {
        weak var authority: PassiveLazyOwnedTextPublication?
        let stamp: PassiveLazyPrependStamp
        let rowID: String

        @MainActor var admitsCurrentRow: Bool { authority?.admits(self) == true }
    }

    /// Only a successful native idle acknowledgement can supply this value.
    /// Strong native objects are used synchronously by the owning shell only.
    struct Retirement {
        let authority: PassiveLazyOwnedTextPublication
        let previous: PassiveLazyPrependRuntime.Publication
        let current: PassiveLazyPrependRuntime.Publication
        let removed: Set<Data>
        let viewport: PassiveLazyViewportReceipt

        fileprivate init(authority: PassiveLazyOwnedTextPublication,
                         previous: PassiveLazyPrependRuntime.Publication, current: PassiveLazyPrependRuntime.Publication,
                         removed: Set<Data>, viewport: PassiveLazyViewportReceipt) {
            self.authority = authority
            self.previous = previous
            self.current = current
            self.removed = removed
            self.viewport = viewport
        }
    }

    private struct HostRecord {
        weak var host: PassiveOwnedMarkdownTextHost?
        let visit: Visit
    }

    #if DEBUG
    var evidence: PassiveLazyRehideEvidence?
    var diagnosticLeaves: [PathClickTextView] { hosts.values.compactMap { $0.host?.child } }
    #endif
    private var current: PassiveLazyPrependRuntime.Publication?
    private var previous: PassiveLazyPrependRuntime.Publication?
    private var currentRows: Set<Data> = []
    private var hosts: [ObjectIdentifier: HostRecord] = [:]

    /// - Input: the actual new lazy body publication, or retired scope.
    /// - Output: its exact visual membership, never active history authority.
    /// - What: same-stamp presentation metadata retirement may retain native
    ///   identity but cannot change row membership; foreign/malformed scopes fail closed.
    /// - Dependencies: immutable native body, byte-exact owner and IDs.
    func record(_ publication: PassiveLazyPrependRuntime.Publication?) {
        guard let publication, publication.stamp.owner == publication.scope.owner,
              publication.stamp.owner.chatID.utf8.elementsEqual(publication.scope.owner.chatID.utf8),
              publication.stamp.projectRoot.utf8.elementsEqual(publication.scope.projectRoot.utf8),
              publication.stamp.hydrationVisitID == publication.scope.hydrationVisitID,
              PassiveLazyPrependRuntime.valid(publication.displayedIDs),
              PassiveLazyPrependRuntime.ordered(publication.displayedIDs, in: publication.rawIDs) else {
            current = nil
            previous = nil
            currentRows = []
            hosts.removeAll()
            #if DEBUG
            evidence = nil
            #endif
            return
        }
        if let old = current, old.stamp == publication.stamp {
            guard old.scope == publication.scope,
                  PassiveLazyPrependRuntime.exact(old.rawIDs, publication.rawIDs),
                  PassiveLazyPrependRuntime.exact(old.displayedIDs, publication.displayedIDs) else {
                record(nil)
                return
            }
        } else if current?.scope == publication.scope, current?.stamp.sourceRevision == publication.stamp.sourceRevision {
            previous = current
        } else {
            previous = nil
        }
        if current == publication { return }
        current = publication
        currentRows = Set(publication.displayedIDs.map { Data($0.utf8) })
    }

    /// - Input: immutable row/stamp supplied by its actual lazy body.
    /// - Output: an explicit opt-in visit, including an already stale offer.
    /// - What: a stale offer cannot silently fall back to a direct native leaf.
    /// - Dependencies: weak scene-owned visual publication.
    func offer(stamp: PassiveLazyPrependStamp, rowID: String) -> Visit {
        .init(authority: self, stamp: stamp, rowID: rowID)
    }

    /// - Input: one cached shell's supplied row visit.
    /// - Output: true only for current exact row membership.
    /// - What: a cached earlier stamp never authorizes a rebuilt child.
    /// - Dependencies: publication identity and byte-exact rows.
    func admits(_ visit: Visit) -> Bool {
        visit.authority === self && current?.stamp == visit.stamp
            && currentRows.contains(Data(visit.rowID.utf8))
    }

    /// - Input: an actually made shell and its admitted row.
    /// - Output: weak host record; no native or scene lifetime retained.
    /// - What: unknown or stale rows cannot register another owner.
    /// - Dependencies: actual current visit and ObjectIdentifier.
    func register(_ host: PassiveOwnedMarkdownTextHost, visit: Visit) {
        guard admits(visit) else { return }
        let id = ObjectIdentifier(host)
        if hosts[id] == nil, hosts.count >= 512 {
            hosts = hosts.filter { $0.value.host != nil }
        }
        hosts[id] = .init(host: host, visit: visit)
    }

    /// - Input: an actually retired/destroyed shell.
    /// - Output: remove only that weak registration.
    /// - What: never evict another fragment of this same row.
    /// - Dependencies: shell identity.
    func unregister(_ host: PassiveOwnedMarkdownTextHost) {
        hosts.removeValue(forKey: ObjectIdentifier(host))
    }

    /// - Input: the actual still-published old body and its proposed retained suffix.
    /// - Output: whether no owned removed text leaf is in active native use.
    /// - What: inspect every registered fragment of those precise removed row IDs,
    ///   including a cached visit from the same source. Never inspect other rows
    ///   or another scene's registry; missing/ambiguous live ownership vetoes.
    /// - Dependencies: old publication, actual local scroll and weak owned shells.
    func permitsIdleRemoval(old: PassiveLazyPrependRuntime.Publication,
                            retainedIDs: [String], scroll: NSScrollView) -> Bool {
        guard current == old, !retainedIDs.isEmpty, retainedIDs.count < old.displayedIDs.count,
              PassiveLazyPrependRuntime.exact(retainedIDs, Array(old.displayedIDs.suffix(retainedIDs.count))),
              scroll.window != nil, scroll.documentView != nil else { return false }
        let removed = Set(old.displayedIDs.prefix(old.displayedIDs.count - retainedIDs.count).map {
            Data($0.utf8)
        })
        for record in hosts.values where removed.contains(Data(record.visit.rowID.utf8)) {
            guard let host = record.host, host.child != nil else { continue }
            let stamp = record.visit.stamp
            guard record.visit.authority === self, stamp.owner == old.stamp.owner,
                  stamp.owner.chatID.utf8.elementsEqual(old.stamp.owner.chatID.utf8),
                  stamp.projectRoot.utf8.elementsEqual(old.stamp.projectRoot.utf8),
                  stamp.hydrationVisitID == old.stamp.hydrationVisitID,
                  stamp.sourceRevision == old.stamp.sourceRevision,
                  host.permitsIdleRemoval(visit: record.visit, scroll: scroll) else { return false }
        }
        return true
    }

    /// - Input: exact current native acknowledgement, old/new visual bodies and
    ///   positive viewport already independently validated against source/protection.
    /// - Output: count of actual separately owned hidden text children retired.
    /// - What: actual viewport and native ack revalidated before EVERY child;
    ///   stale, visible, foreign, selected or first-responder shells remain untouched.
    ///   No SwiftUI-owned shell or arbitrary native ancestor is removed.
    /// - Dependencies: current visual membership, weak hosts and real native registry.
    func retireAcknowledged(acknowledgement: PassiveLazyResidentTailTrim.IdleRehideAcknowledgement,
                            new: PassiveLazyPrependRuntime.Publication,
                            removedIDs: [String], viewport: PassiveLazyViewportReceipt,
                            native: PassiveLazyPrependRuntime, ledger: PassiveChatRemountLedger,
                            stillCurrent: @MainActor () -> Bool) -> Int {
        guard let old = previous, current == new, old.scope == new.scope,
              old.stamp.sourceRevision == new.stamp.sourceRevision, old.stamp != new.stamp,
              PassiveLazyPrependRuntime.exact(old.rawIDs, new.rawIDs),
              !removedIDs.isEmpty, Set(removedIDs).count == removedIDs.count,
              old.displayedIDs.count > new.displayedIDs.count,
              PassiveLazyPrependRuntime.exact(removedIDs,
                  Array(old.displayedIDs.prefix(old.displayedIDs.count - new.displayedIDs.count))),
              PassiveLazyPrependRuntime.exact(new.displayedIDs, Array(old.displayedIDs.suffix(new.displayedIDs.count)))
              else { return 0 }
        let removed = Set(removedIDs.map { Data($0.utf8) })
        guard removed.isDisjoint(with: currentRows), viewport.isAtPhysicalBottom, viewport.isScrollable,
              removed.isDisjoint(with: viewport.observedVisibleIDs) else { return 0 }
        let retirement = Retirement(authority: self, previous: old, current: new, removed: removed, viewport: viewport)
        let candidates = hosts.values.filter {
            $0.visit.stamp == old.stamp && removed.contains(Data($0.visit.rowID.utf8))
        }.compactMap(\.host)
        var retired = 0
        for host in candidates {
            guard stillCurrent(), let live = native.registry.observedViewportReceipt(stamp: new.stamp,
                    presentedIDs: new.displayedIDs, ledger: ledger), live == viewport,
                  let acknowledged = acknowledgement.exactHiddenIDs(current: new, registry: native.registry, ledger: ledger),
                  PassiveLazyPrependRuntime.exact(acknowledged, removedIDs),
                  let scroll = ledger.currentLazyNativeScroll(lease: live.lease),
                  ledger.currentMapping(lease: live.lease) == live.mapping else { break }
            if host.retireOwnedChild(retirement, scroll: scroll) { retired += 1 }
        }
        return retired
    }

    /// - Input: exact synchronous per-shell retirement permit and cached row.
    /// - Output: true only for a retired row of the previous actual visual body.
    /// - What: membership alone never authorizes native removal.
    /// - Dependencies: exact previous/current publications.
    func stillRetires(_ retirement: Retirement, visit: Visit) -> Bool {
        retirement.authority === self && visit.authority === self && current == retirement.current
            && previous == retirement.previous && visit.stamp == retirement.previous.stamp
            && retirement.removed.contains(Data(visit.rowID.utf8))
            && !currentRows.contains(Data(visit.rowID.utf8))
    }
}

private struct PassiveLazyOwnedTextVisitKey: EnvironmentKey {
    static let defaultValue: PassiveLazyOwnedTextPublication.Visit? = nil
}

extension EnvironmentValues {
    /// Opt-in only: ordinary/eager/active direct text representables retain
    /// their existing native root when no exact lazy visit was supplied.
    var passiveLazyOwnedTextVisit: PassiveLazyOwnedTextPublication.Visit? {
        get { self[PassiveLazyOwnedTextVisitKey.self] }
        set { self[PassiveLazyOwnedTextVisitKey.self] = newValue }
    }
}
