import AppKit
import Foundation
import SwiftUI
import MyCoderServices

/// Read-only use protection for ordinary inline direct text. This is not
/// canonical lazy membership and grants no native detachment or scrolling.
/// A native acknowledgement and a genuine pool return remain separate proofs.
@MainActor
final class PassiveInlineNativeTextMembership {
    struct Visit: Sendable {
        weak var authority: PassiveInlineNativeTextMembership?
        let stamp: PassiveLazyPrependStamp
        let key: PassiveInlinePreviewRowKey
    }

    private struct Publication: Equatable, Sendable {
        let id: UUID
        let scope: PassiveVisualHistoryScope
        let nativeStamp: PassiveLazyPrependStamp
        let previewStamp: PassiveLazyPrependStamp
        let keys: [PassiveInlinePreviewRowKey]
        let keySet: Set<PassiveInlinePreviewRowKey>
    }

    private struct Fragment {
        weak var leaf: PathClickTextView?
        let visit: Visit
    }

    private var current: Publication?
    private var previous: Publication?
    private var fragments: [ObjectIdentifier: Fragment] = [:]

    /// - Input: actual prepared inline presentation, or departing/redacted one.
    /// - Output: exact typed key membership for this separate preview registry.
    /// - What: retained keys survive prepend/rollback; stale rows are never new
    ///   current membership. Only weak direct text registrations are retained.
    /// - Dependencies: source-issued page metadata and byte-exact preview stamp.
    func record(page: PassiveInlineHistoryPresentation?) {
        guard let page, let next = publication(page) else {
            current = nil
            previous = nil
            fragments.removeAll()
            return
        }
        guard current != next else { return }
        if let old = current, old.scope == next.scope, old.nativeStamp == next.nativeStamp,
           old.previewStamp == next.previewStamp {
            previous = old
        } else {
            previous = nil
            fragments.removeAll()
        }
        current = next
    }

    /// - Input: exact renderer's typed inline key. - Output: explicit scoped offer.
    /// - What: never mint an ordinary canonical row or a native operation.
    /// - Dependencies: the inline publication and independent registry.
    func offer(stamp: PassiveLazyPrependStamp, key: PassiveInlinePreviewRowKey) -> Visit {
        .init(authority: self, stamp: stamp, key: key)
    }

    /// - Input: actual direct renderer lifecycle and the supplied offer.
    /// - Output: weak native-use registration for the exact key.
    /// - What: late previous-key callbacks may preserve a veto, never admit
    ///   a removed key as current. Invalid owners cannot be silently trusted.
    /// - Dependencies: current/previous typed body and native leaf identity.
    func register(_ leaf: PathClickTextView, visit: Visit) {
        let id = ObjectIdentifier(leaf)
        guard visit.authority === self, let current, visit.stamp == current.previewStamp,
              current.keySet.contains(visit.key) || previous?.keySet.contains(visit.key) == true
        else {
            fragments.removeValue(forKey: id)
            return
        }
        if fragments[id] == nil, fragments.count >= 512 {
            fragments = fragments.filter { $0.value.leaf != nil }
        }
        fragments[id] = .init(leaf: leaf, visit: visit)
    }

    /// - Input: genuine direct representable teardown or changed scene offer.
    /// - Output: remove only this actual leaf's weak registration.
    /// - What: never detach a view or evict its sibling fragments.
    /// - Dependencies: direct coordinator's lifecycle.
    func unregister(_ leaf: PathClickTextView) {
        fragments.removeValue(forKey: ObjectIdentifier(leaf))
    }

    /// - Input: exact still-mounted old page, strict earlier prefix and actual local scroll.
    /// - Output: whether no affected direct text leaf is in active native use.
    /// - What: calling before reserve and again before publication protects
    ///   selection, marked text and first responder; no native pointer moves.
    /// - Dependencies: caller's live viewport lease, registered typed key and actual receipt.
    func permitsIdleRemoval(page: PassiveInlineHistoryPresentation,
                            removedIDs: [String], scroll: NSScrollView) -> Bool {
        guard let old = publication(page), current == old,
              let removed = removedKeys(removedIDs, from: old) else { return false }
        return permits(removed, old: old, scroll: scroll, afterAcknowledgement: false)
    }

    /// - Input: exact unchanged inline page and caller-authorized elapsed older rows.
    /// - Output: each independently admitted ID whose native use is absent.
    /// - What: no body, row, geometry, selection or pointer is changed. An actual
    ///   still-live inline fragment vetoes only its own row; unknown active direct
    ///   text fails closed. Genuine detached pool return is required separately.
    /// - Dependencies: exact current typed page, native document and scoped receipt.
    func permittedIdleDetachedCacheIDs(page: PassiveInlineHistoryPresentation,
                                       targetIDs: [String], scroll: NSScrollView) -> [String] {
        guard let old = publication(page), current == old, !targetIDs.isEmpty,
              let window = scroll.window, let document = scroll.documentView else { return [] }
        let targets = Set(targetIDs.map { Data($0.utf8) })
        let known = Set(old.keys.lazy.filter { $0.index < 0 }.map(\.messageID))
        guard targets.count == targetIDs.count, targets.isSubset(of: known) else { return [] }
        var blocked = Set<Data>()
        for record in fragments.values where targets.contains(record.visit.key.messageID) {
            // Even an uncertain or detached but still-live registered native
            // fragment must not be confused with a genuine detached return.
            if record.leaf != nil { blocked.insert(record.visit.key.messageID) }
        }
        var pending: [NSView] = [document]
        var visited = 0
        while let view = pending.popLast() {
            visited += 1
            guard visited <= 20_000 else { return [] }
            if let leaf = view as? PathClickTextView {
                if let row = leaf.renderPoolRowReceipt, targets.contains(Data(row.messageID.utf8)) {
                    // Includes a matching live leaf not registered by the inline
                    // representable; no fabricated absence via missing registry.
                    blocked.insert(Data(row.messageID.utf8))
                } else if leaf.renderPoolRowReceipt == nil, !(leaf.superview is PassiveOwnedMarkdownTextHost),
                          inUse(leaf, window: window) { return [] }
            }
            pending.append(contentsOf: view.subviews)
        }
        if let leaf = window.firstResponder as? PathClickTextView, let row = leaf.renderPoolRowReceipt,
           row.display == old.scope.owner, row.display.chatID.utf8.elementsEqual(old.scope.owner.chatID.utf8) {
            blocked.insert(Data(row.messageID.utf8))
        }
        return targetIDs.filter { !blocked.contains(Data($0.utf8)) }
    }

    /// - Input: actual acknowledged replacement and its exact old removed prefix.
    /// - Output: only a negative native-use gate for genuine detached returns.
    /// - What: a still-live direct SwiftUI leaf must never be force detached.
    ///   No registration, selection, native layout or ARC release is fabricated.
    /// - Dependencies: separately confirmed native acknowledgement and exact source membership.
    func permitsAcknowledgedRemoval(old: PassiveInlineHistoryPresentation, new: PassiveInlineHistoryPresentation,
                                    removedIDs: [String], scroll: NSScrollView) -> Bool {
        guard let before = publication(old), let after = publication(new),
              previous == before, current == after,
              before.id != after.id, before.scope == after.scope,
              before.nativeStamp == after.nativeStamp, before.previewStamp == after.previewStamp,
              let removed = removedKeys(removedIDs, from: before),
              after.keys == Array(before.keys.dropFirst(removedIDs.count)) else { return false }
        return permits(removed, old: before, scroll: scroll, afterAcknowledgement: true)
    }

    /// - Input: actual authorized inline page. - Output: exact metadata only.
    /// - What: raw canonical IDs never substitute for independently issued entry keys.
    /// - Dependencies: immutable scope, independent stamps and contiguous entry identities.
    private func publication(_ page: PassiveInlineHistoryPresentation) -> Publication? {
        let stamp = page.previewStamp, native = page.nativeStamp
        guard page.contentAuthorized, !page.entries.isEmpty, stamp != native,
              [stamp, native].allSatisfy({ item in
                  item.owner == page.scope.owner
                      && item.owner.chatID.utf8.elementsEqual(page.scope.owner.chatID.utf8)
                      && item.projectRoot.utf8.elementsEqual(page.scope.projectRoot.utf8)
                      && item.hydrationVisitID == page.scope.hydrationVisitID
                      && item.sourceRevision == page.scope.sourceRevision
              }) else { return nil }
        let keys = page.entries.map(\.key)
        let first = keys[0].index
        guard first <= Int.max - keys.count, Set(keys.map(\.messageID)).count == keys.count,
              zip(page.entries, keys.indices).allSatisfy({ entry, offset in
                  !entry.key.messageID.isEmpty && entry.key.messageID == Data(entry.row.messageID.utf8)
                      && entry.key.index == first + offset && entry.row.index == entry.key.index
                      && entry.row.receipt.index == entry.key.index
              }) else { return nil }
        return .init(id: page.id, scope: page.scope, nativeStamp: native, previewStamp: stamp, keys: keys, keySet: Set(keys))
    }

    /// - Input: proposed removed raw IDs and actual old typed keys.
    /// - Output: exact whole negative-ordinal prefix key set, or no authority.
    /// - What: never protect/release a latest-ten row or a canonical raw row.
    /// - Dependencies: source-issued ordinals and byte-exact persisted IDs.
    private func removedKeys(_ ids: [String], from old: Publication) -> Set<PassiveInlinePreviewRowKey>? {
        guard !ids.isEmpty, ids.count < old.keys.count else { return nil }
        let prefix = old.keys.prefix(ids.count)
        guard prefix.allSatisfy({ $0.index < 0 }),
              zip(ids, prefix).allSatisfy({ Data($0.0.utf8) == $0.1.messageID }) else { return nil }
        return Set(prefix)
    }

    /// - Input: candidate typed keys, exact old metadata and actual local attachment.
    /// - Output: absence of known/ambiguous candidate native use.
    /// - What: inspect only candidate weak registrations and one bounded native
    ///   document walk at retirement, not on every layout or scroll. An untracked
    ///   candidate native leaf cannot grant a release just by lacking a marker.
    /// - Dependencies: actual AppKit ownership, native text interaction and typed key membership.
    private func permits(_ keys: Set<PassiveInlinePreviewRowKey>, old: Publication, scroll: NSScrollView,
                         afterAcknowledgement: Bool) -> Bool {
        guard let window = scroll.window, let document = scroll.documentView else { return false }
        for record in fragments.values where keys.contains(record.visit.key) {
            guard let leaf = record.leaf else { continue }
            guard !afterAcknowledgement, record.visit.authority === self,
                  record.visit.stamp == old.previewStamp,
                  exactLeaf(leaf, key: record.visit.key, owner: old.scope.owner),
                  !inUse(leaf, window: window) else { return false }
            if leaf.window != nil {
                guard leaf.window === window, leaf.enclosingScrollView === scroll,
                      leaf.isDescendant(of: document) else { return false }
            }
        }
        let ids = Set(keys.map(\.messageID))
        var pending: [NSView] = [document]
        var visited = 0
        while let view = pending.popLast() {
            visited += 1
            guard visited <= 20_000 else { return false }
            if let leaf = view as? PathClickTextView {
                if let receipt = leaf.renderPoolRowReceipt, ids.contains(Data(receipt.messageID.utf8)) {
                    guard !afterAcknowledgement, let record = fragments[ObjectIdentifier(leaf)],
                          record.leaf === leaf, keys.contains(record.visit.key),
                          record.visit.stamp == old.previewStamp, record.visit.authority === self,
                          leaf.window === window, leaf.enclosingScrollView === scroll,
                          leaf.isDescendant(of: document),
                          exactLeaf(leaf, key: record.visit.key, owner: old.scope.owner),
                          !inUse(leaf, window: window) else { return false }
                } else if leaf.renderPoolRowReceipt == nil, !(leaf.superview is PassiveOwnedMarkdownTextHost),
                          inUse(leaf, window: window) {
                    // No exact candidate/retained identity for active direct text.
                    return false
                }
            }
            pending.append(contentsOf: view.subviews)
        }
        if let leaf = window.firstResponder as? PathClickTextView,
           let receipt = leaf.renderPoolRowReceipt, receipt.display == old.scope.owner,
           receipt.display.chatID.utf8.elementsEqual(old.scope.owner.chatID.utf8),
           ids.contains(Data(receipt.messageID.utf8)) { return false }
        return true
    }

    /// - Input: real direct leaf and exact preview key. - Output: same scene/row native receipt proof.
    /// - What: missing or cross-scene receipt/lease/owner is not eligible.
    /// - Dependencies: existing passive pool provenance, not canonical membership.
    private func exactLeaf(_ leaf: PathClickTextView, key: PassiveInlinePreviewRowKey,
                           owner: ChatTurnDisplayPolicy.Owner) -> Bool {
        guard !(leaf.superview is PassiveOwnedMarkdownTextHost),
              let receipt = leaf.renderPoolRowReceipt, receipt.display == owner,
              receipt.display.chatID.utf8.elementsEqual(owner.chatID.utf8),
              Data(receipt.messageID.utf8) == key.messageID,
              leaf.renderPoolOwnerID == owner.windowID, let pool = leaf.renderPool,
              let authorization = leaf.renderPoolReturnAuthorization,
              authorization.ownerID == owner.windowID, authorization.isAuthorized(for: pool)
        else { return false }
        return true
    }

    /// - Input: actual native leaf and local window. - Output: current native interaction.
    /// - What: preserve even a collapsed selection when this text owns the responder.
    /// - Dependencies: AppKit selected range, actual marked text and first responder.
    private func inUse(_ leaf: PathClickTextView, window: NSWindow) -> Bool {
        if leaf.selectedRange().length > 0 || leaf.hasMarkedText() { return true }
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === leaf || responder.isDescendant(of: leaf)
    }
}

private struct PassiveInlineNativeTextVisitKey: EnvironmentKey {
    static let defaultValue: PassiveInlineNativeTextMembership.Visit? = nil
}

extension EnvironmentValues {
    var passiveInlineNativeTextVisit: PassiveInlineNativeTextMembership.Visit? {
        get { self[PassiveInlineNativeTextVisitKey.self] }
        set { self[PassiveInlineNativeTextVisitKey.self] = newValue }
    }
}
