import AppKit

import MyCoderCore
import MyCoderServices
import MyCoderStorage
/// Пул готовых `PathClickTextView` с уже выполненной TextKit-раскладкой.
/// Когда LazyVStack пересоздаёт строку, `SelectableMarkdownTextView` берёт
/// view из пула вместо создания нового `NSTextView` и повторной раскладки
/// глифов — это ключевая часть «отрендеренного сообщения» из плана.
///
/// Пул живёт только в памяти программы и очищается при выходе. Ключ —
/// полный профиль рендера (`MarkdownAttributedStringBuilder.RenderKey`):
/// текст, шрифт, цвета, настройки кода, projectRoot. View с другим
/// профилем не переиспользуются.
///
/// Лимит памяти: `maxCachedViews` view суммарно (как у кэша пар). При
/// превышении вытесняется самый старый view — так пул не может расти
/// бесконечно, даже если чатов/строк в сессии очень много.
///
/// Защита от повторного родительства: в пул принимаются и из пула
/// выдаются только view с `superview == nil && window == nil`. Занятые
/// view отбрасываются (счётчик `discards`), чтобы одна вью не оказалась
/// в двух местах иерархии.
@MainActor
package final class RenderedTextViewPool {
    /// Верхняя граница числа view в пуле (FIFO-вытеснение).
    package static let maxCachedViews = 512

    /// - Input: нет.
    /// - Output: пустой пул.
    /// - What: экземпляр принадлежит `AppUIServices` своего окна.
    /// - Dependencies: нет.
    package init() {}

    /// - Input: none.
    /// - Output: unique lease for one passive scene lifetime.
    /// - What: authorizes scoped returns only while the scene is owned.
    /// - Dependencies: PassiveTextPoolSceneLease.
    package func createSceneLease() -> PassiveTextPoolSceneLease {
        PassiveTextPoolSceneLease(pool: self)
    }

    /// A shared pool keeps one capacity budget across all mounted scenes.
    /// An unscoped caller keeps the original anonymous reuse behavior.
    private struct BucketKey: Hashable {
        let renderKey: MarkdownAttributedStringBuilder.RenderKey
        let owner: UUID?
    }

    private struct Entry {
        let sceneAuthorization: PassiveTextPoolSceneReturnAuthorization?
        let view: PathClickTextView
        let returnedAt: ContinuousClock.Instant
        let rowReceipt: PassiveTextPoolRowReceipt?
        let nativeRepresentableReturn: Bool
    }
    let scopedReturns = PassiveTextPoolScopedReturnObservations()
    let liveFragments = PassiveTextPoolLiveFragments()

    private var available: [BucketKey: [Entry]] = [:]
    /// Порядок ключей по первой вставке (старый → новый) для эвикции.
    private var keyOrder: [BucketKey] = []
    private var totalCached = 0

    /// - Input: none.
    /// - Output: stored view, unique bucket and FIFO-key counts.
    /// - What: read-only memory accounting without exposing full render-key text.
    /// - Dependencies: totalCached, available, keyOrder.
    package var occupancy: (views: Int, profiles: Int, orderedProfiles: Int) {
        (totalCached, available.count, keyOrder.count)
    }

    /// - Input: the exact mounted display owner's ID.
    /// - Output: logical pool-entry counts without render-key text.
    /// - What: counts only that owner's buckets, not process RAM or mounted
    ///   view totals. Stale attached entries remain counted until dequeued.
    /// - Dependencies: available, keyOrder.
    package func occupancy(owner: UUID) -> (views: Int, profiles: Int, orderedProfiles: Int) {
        var views = 0
        var profiles = 0
        for (key, entries) in available where key.owner == owner {
            views += entries.count
            profiles += 1
        }
        let orderedProfiles = keyOrder.reduce(0) { count, key in
            count + (key.owner == owner ? 1 : 0)
        }
        return (views, profiles, orderedProfiles)
    }

    /// - Input: one exact passive row receipt.
    /// - Output: logical detached pool-entry count with that immutable receipt.
    /// - What: ignores unknown/mismatched provenance without exposing content.
    /// - Dependencies: available.
    package func occupancy(receipt: PassiveTextPoolRowReceipt) -> Int {
        available.reduce(0) { count, bucket in
            guard bucket.key.owner == receipt.display.windowID else { return count }
            return count + bucket.value.lazy.filter { $0.rowReceipt == receipt }.count
        }
    }

    /// - Input: the exact passive owner and a caller-authorized monotonic cutoff.
    /// - Output: number of its detached entries removed from this shared pool.
    /// - What: removes only matching detached entries returned at/before the cutoff;
    ///   no timer, viewport inference, turn policy, or active hierarchy mutation.
    /// - Dependencies: available, keyOrder, replaceBucket and ContinuousClock.
    @discardableResult
    package func releaseDetached(owner: UUID, returnedAtOrBefore cutoff: ContinuousClock.Instant) -> Int {
        releaseDetached(owner: owner, cutoff: cutoff) { _ in true }
    }

    /// - Input: exact display generation, already-authorized row IDs, detached cutoff.
    /// - Output: number of matching detached entries removed from the existing pool.
    /// - What: no timer or inference of visibility, turn membership, or eligibility.
    ///   A caller must independently prove those facts in the current live display.
    /// - Dependencies: immutable entry receipt and the pool's detached/age filter.
    @discardableResult
    package func releaseDetached(
        display: ChatTurnDisplayPolicy.Owner,
        authorizedMessageIDs: Set<String>,
        returnedAtOrBefore cutoff: ContinuousClock.Instant
    ) -> Int {
        releaseMatchingRows(display: display, authorizedMessageIDs: authorizedMessageIDs, cutoff: cutoff)
    }

    /// - Input: display, approved identifiers, cutoff and optional receipt collector.
    /// - Output: existing detached-layout removal count.
    /// - What: preserves exact authorization matching for both release APIs.
    /// - Dependencies: releaseDetached, immutable row receipt.
    private func releaseMatchingRows(display: ChatTurnDisplayPolicy.Owner,
                                     authorizedMessageIDs: Set<String>, cutoff: ContinuousClock.Instant,
                                     requiredAuthorization: PassiveTextPoolSceneReturnAuthorization? = nil,
                                     requireRepresentableReturn: Bool = false,
                                     onRemoved: ((Entry) -> Void)? = nil) -> Int {
        guard !display.chatID.isEmpty, !authorizedMessageIDs.isEmpty else { return 0 }
        return releaseDetached(owner: display.windowID, cutoff: cutoff, onRemoved: onRemoved) { entry in
            guard let receipt = entry.rowReceipt, receipt.display == display,
                  receipt.display.chatID.utf8.elementsEqual(display.chatID.utf8),
                  requiredAuthorization.map({ entry.sceneAuthorization?.isAuthorized(for: self, matching: $0) == true }) != false,
                  !requireRepresentableReturn || entry.nativeRepresentableReturn else { return false }
            // Swift String/Set equality accepts canonically equivalent Unicode.
            // Persisted row identities are exact UTF-8, never normalized here.
            return authorizedMessageIDs.contains { $0.utf8.elementsEqual(receipt.messageID.utf8) }
        }
    }

    /// - Input: acknowledged hidden display, exact row IDs, cutoff and live scene return authorization.
    /// - Output: actual count of this display's detached views released; zero for stale or foreign owner.
    /// - What: fence the existing exact row release with real mounted-scene lifetime and pool identity.
    ///   This does not infer hidden rows, schedule a timer, or touch an attached layout.
    /// - Dependencies: weak scene authorization and existing detached row release.
    @discardableResult
    package func releaseDetached(
        display: ChatTurnDisplayPolicy.Owner,
        authorizedMessageIDs: Set<String>,
        returnedAtOrBefore cutoff: ContinuousClock.Instant,
        authorization: PassiveTextPoolSceneReturnAuthorization
    ) -> Int {
        guard authorization.ownerID == display.windowID, authorization.isAuthorized(for: self) else { return 0 }
        return releaseDetached(display: display, authorizedMessageIDs: authorizedMessageIDs,
                               returnedAtOrBefore: cutoff)
    }

    /// - Input: the same acknowledged idle release and its live scene authorization.
    /// - Output: original removal count and receipts of actually removed live-lease entries.
    /// - What: old callers preserve removal policy; strict callers retain legacy or unmatched lease entries.
    /// - Dependencies: releaseMatchingRows, exact scene lease.
    func releaseScopedDetachedRows(display: ChatTurnDisplayPolicy.Owner, authorizedMessageIDs: Set<String>,
                                   returnedAtOrBefore cutoff: ContinuousClock.Instant,
                                   authorization: PassiveTextPoolSceneReturnAuthorization, requireMatchingSceneLease: Bool = false,
                                   requireRepresentableReturn: Bool = false)
        -> (count: Int, scopedRows: [PassiveTextPoolRowReceipt]) {
        guard authorization.ownerID == display.windowID, authorization.isAuthorized(for: self) else {
            return (0, [])
        }
        var rows: [PassiveTextPoolRowReceipt] = []
        let count = releaseMatchingRows(display: display, authorizedMessageIDs: authorizedMessageIDs,
                                        cutoff: cutoff, requiredAuthorization: requireMatchingSceneLease ? authorization : nil,
                                        requireRepresentableReturn: requireRepresentableReturn) { entry in
            if let receipt = entry.rowReceipt,
               entry.sceneAuthorization?.isAuthorized(for: self, matching: authorization) == true {
                rows.append(receipt)
            }
        }
        return (count, rows)
    }

    /// - Input: scene owner, detached cutoff and a synchronous eligibility predicate.
    /// - Output: number of removed layouts; updates both bucket and FIFO accounting.
    /// - What: removes only detached entries, never reparenting or mutating a view.
    /// - Dependencies: available, keyOrder and replaceBucket.
    private func releaseDetached(
        owner: UUID, cutoff: ContinuousClock.Instant, onRemoved: ((Entry) -> Void)? = nil,
        matching matches: (Entry) -> Bool
    ) -> Int {
        removeDetached(owner: owner, onRemoved: onRemoved) { entry in
            entry.returnedAt <= cutoff && matches(entry)
        }
    }

    /// - Input: exact expired scene lease ID.
    /// - Output: none.
    /// - What: releases only its detached authorized entries, never live views,
    ///   unrelated legacy buckets or another scene. There is no retired-ID list.
    /// - Dependencies: entry's weak authorization and removeDetached.
    fileprivate func retireSceneOwner(_ owner: UUID) {
        scopedReturns.cancel(ownerID: owner)
        _ = removeDetached(owner: owner) { entry in
            guard let authorization = entry.sceneAuthorization else { return false }
            return !authorization.isAuthorized(for: self)
        }
    }

    /// - Input: one owner and a synchronous entry predicate.
    /// - Output: removed count.
    /// - What: edits only pool ownership; skips views attached to a native hierarchy.
    /// - Dependencies: available, keyOrder, replaceBucket.
    private func removeDetached(owner: UUID, onRemoved: ((Entry) -> Void)? = nil,
                                matching matches: (Entry) -> Bool) -> Int {
        var released = 0
        for key in keyOrder.filter({ $0.owner == owner }) {
            guard let entries = available[key] else { continue }
            let retained = entries.filter { entry in
                if entry.view.superview != nil || entry.view.window != nil || !matches(entry) { return true }
                onRemoved?(entry)
                return false
            }
            let removed = entries.count - retained.count
            guard removed > 0 else { continue }
            replaceBucket(retained, for: key)
            totalCached -= removed
            released += removed
        }
        return released
    }

    /// Сколько view выдано из пула (повторных использований).
    private(set) var dequeues = 0
    /// Сколько view возвращено в пул.
    private(set) var returns = 0
    /// Сколько view отбраковано (ещё в иерархии или вне пула).
    private(set) var discards = 0

    /// Достать готовый view по профилю рендера. Возвращает nil, если
    /// подходящего свободного view нет (тогда вызывающий создаёт новый).
    ///
    /// Вход: `key` — профиль рендера.
    /// Выход: `PathClickTextView` или nil.
    /// Зависимости: `MarkdownAttributedStringBuilder.RenderKey`.
    /// - Input: `key` — MarkdownAttributedStringBuilder.RenderKey
    /// - Output: PathClickTextView?
    /// - What: Достать готовый view по профилю рендера. Возвращает nil, если подходящего свободного view нет (тогда вызывающий создаёт новый).
    /// - Dependencies: `MarkdownAttributedStringBuilder`, `RenderKey`, `PathClickTextView`
    package func dequeue(
        key: MarkdownAttributedStringBuilder.RenderKey,
        authorization: PassiveTextPoolSceneReturnAuthorization
    ) -> PathClickTextView? {
        guard authorization.isAuthorized(for: self) else { return nil }
        return dequeue(key: key, owner: authorization.ownerID)
    }

    /// - Input: original render profile and unscoped or legacy owner.
    /// - Output: a detached reusable view or nil.
    /// - What: maintains the existing pool lookup and accounting.
    /// - Dependencies: available, replaceBucket, sceneAuthorization.
    package func dequeue(key: MarkdownAttributedStringBuilder.RenderKey, owner: UUID? = nil) -> PathClickTextView? {
        let bucket = BucketKey(renderKey: key, owner: owner)
        guard var views = available[bucket], !views.isEmpty else { return nil }
        while let entry = views.popLast() {
            let candidate = entry.view
            // Every popped view leaves this pool, even if it has become attached.
            totalCached -= 1
            guard entry.sceneAuthorization?.isAuthorized(for: self) != false,
                  candidate.superview == nil, candidate.window == nil else {
                // View ещё в иерархии — не выдаём (защита от повторного
                // родительства) и не держим в пуле.
                discards += 1
                continue
            }
            replaceBucket(views, for: bucket)
            // A returned view cannot carry its expired detached-row receipt into a new mount.
            candidate.renderPoolRowReceipt = nil
            dequeues += 1
            return candidate
        }
        replaceBucket([], for: bucket)
        return nil
    }

    /// Вернуть view в пул после отцепления от иерархии.
    ///
    /// Вход: `view`; `key` — профиль рендера.
    /// Выход: нет (view либо сохранён, либо отбракован).
    /// Зависимости: нет.
    /// - Input: `view` — PathClickTextView, `key` — MarkdownAttributedStringBuilder.RenderKey
    /// - Output: нет
    /// - What: Вернуть view в пул после отцепления от иерархии.
    /// - Dependencies: `PathClickTextView`, `MarkdownAttributedStringBuilder`, `RenderKey`
    package func enqueue(_ view: PathClickTextView, key: MarkdownAttributedStringBuilder.RenderKey,
                         owner: UUID? = nil, returnedAt: ContinuousClock.Instant = ContinuousClock.now,
                         rowReceipt: PassiveTextPoolRowReceipt? = nil) {
        _ = view.takeNativePoolReturnReceipt(pool: self, authorization: nil)
        _ = insertDetached(view, key: key, owner: owner, returnedAt: returnedAt, rowReceipt: rowReceipt,
                          sceneAuthorization: nil, nativeRepresentableReturn: false)
    }

    /// - Input: detached view, profile and original scene return authorization.
    /// - Output: none.
    /// - What: expired/wrong-pool returns are rejected before capacity or bucket mutation.
    ///   A scoped late return never falls back to anonymous reuse.
    /// - Dependencies: weak authorization, insertDetached.
    package func enqueue(_ view: PathClickTextView, key: MarkdownAttributedStringBuilder.RenderKey,
                         authorization: PassiveTextPoolSceneReturnAuthorization,
                         returnedAt: ContinuousClock.Instant = ContinuousClock.now,
                         rowReceipt: PassiveTextPoolRowReceipt? = nil) {
        let witness = view.takeNativePoolReturnReceipt(pool: self, authorization: authorization)
        let actualReturn = witness != nil && witness == rowReceipt
        guard authorization.isAuthorized(for: self) else {
            discards += 1
            return
        }
        if let receipt = insertDetached(view, key: key, owner: authorization.ownerID, returnedAt: returnedAt,
                                       rowReceipt: rowReceipt, sceneAuthorization: authorization,
                                       nativeRepresentableReturn: actualReturn), actualReturn {
            scopedReturns.noteReturn(receipt, pool: self, authorization: authorization)
        }
    }

    /// - Input: already checked owner and optional scoped authorization.
    /// - Output: actually stored row receipt, if any.
    /// - What: existing shared accounting and physical detach check.
    /// - Dependencies: available, keyOrder, totalCached.
    private func insertDetached(
        _ view: PathClickTextView, key: MarkdownAttributedStringBuilder.RenderKey,
        owner: UUID?, returnedAt: ContinuousClock.Instant, rowReceipt: PassiveTextPoolRowReceipt?,
        sceneAuthorization: PassiveTextPoolSceneReturnAuthorization?, nativeRepresentableReturn: Bool
    ) -> PassiveTextPoolRowReceipt? {
        guard view.superview == nil, view.window == nil else {
            discards += 1
            return nil
        }
        if totalCached >= Self.maxCachedViews {
            evictOne()
        }
        let bucket = BucketKey(renderKey: key, owner: owner)
        if available[bucket] == nil {
            keyOrder.append(bucket)
        }
        let receipt: PassiveTextPoolRowReceipt?
        if let rowReceipt, let owner, rowReceipt.display.windowID == owner,
           !rowReceipt.display.chatID.isEmpty, !rowReceipt.messageID.isEmpty {
            receipt = rowReceipt
        } else {
            receipt = nil
        }
        available[bucket, default: []].append(Entry(sceneAuthorization: sceneAuthorization, view: view,
                                                     returnedAt: returnedAt, rowReceipt: receipt,
                                                     nativeRepresentableReturn: nativeRepresentableReturn && receipt != nil))
        totalCached += 1
        returns += 1
        return receipt
    }

    /// Полностью очистить пул (тесты/выход).
    /// - Input: нет
    /// - Output: нет
    /// - What: Полностью очистить пул (тесты/выход).
    /// - Dependencies: нет
    package func reset() {
        scopedReturns.cancelAll()
        available = [:]
        keyOrder = []
        totalCached = 0
        dequeues = 0
        returns = 0
        discards = 0
    }

    // MARK: - Private

    /// - Input: remaining views and their render profile.
    /// - Output: none.
    /// - What: forgets both full-text key copies when no cached views remain.
    /// - Dependencies: available, keyOrder.
    private func replaceBucket(_ views: [Entry], for key: BucketKey) {
        if views.isEmpty {
            available.removeValue(forKey: key)
            keyOrder.removeAll { $0 == key }
        } else {
            available[key] = views
        }
    }

    /// Вытеснить один самый старый view (FIFO по добавлению).
    ///
    /// Убирает последний view первого непустого ключа в `keyOrder`;
    /// если ключ опустел — удаляет его из порядка. Вызывается только при
    /// переполнении пула.
    /// - Input: нет
    /// - Output: нет
    /// - What: Вытеснить один самый старый view (FIFO по добавлению).
    /// - Dependencies: нет
    private func evictOne() {
        while let firstKey = keyOrder.first {
            if var views = available[firstKey], !views.isEmpty {
                views.removeLast()
                available[firstKey] = views
                totalCached -= 1
                if views.isEmpty {
                    available.removeValue(forKey: firstKey)
                    keyOrder.removeFirst()
                }
                return
            }
            available.removeValue(forKey: firstKey)
            keyOrder.removeFirst()
        }
    }
}

/// This token belongs to a genuinely mounted scene, not a selected chat.
/// A detached layout and its return authorization never own the token.
@MainActor
package final class PassiveTextPoolSceneLease {
    package let ownerID = UUID()
    fileprivate weak var pool: RenderedTextViewPool?
    private let onRetire: @Sendable (UUID) -> Void

    fileprivate init(pool: RenderedTextViewPool) {
        self.pool = pool
        // A nonisolated deinit reads only immutable Sendable values.
        // This callback captures the main-actor pool weakly; all cache
        // mutation happens in a fresh explicitly main-actor task.
        onRetire = { [weak pool] owner in
            Task { @MainActor [weak pool] in pool?.retireSceneOwner(owner) }
        }
    }

    deinit { onRetire(ownerID) }

    package var returnAuthorization: PassiveTextPoolSceneReturnAuthorization {
        PassiveTextPoolSceneReturnAuthorization(lease: self)
    }
}

/// Keeps the original scene identity but not its lifetime. A late return
/// fails immediately after lease destruction, even before cleanup runs.
@MainActor
package final class PassiveTextPoolSceneReturnAuthorization {
    package let ownerID: UUID
    private weak var lease: PassiveTextPoolSceneLease?

    fileprivate init(lease: PassiveTextPoolSceneLease) {
        ownerID = lease.ownerID
        self.lease = lease
    }

    /// - Input: the exact pool and, when specified, another authorization for the same lease.
    /// - Output: true only while the originating scene lease remains live for this pool.
    /// - What: reject late or foreign returns without keeping the scene alive.
    /// - Dependencies: weak lease, immutable owner identity and pool identity.
    func isAuthorized(for pool: RenderedTextViewPool,
                      matching other: PassiveTextPoolSceneReturnAuthorization? = nil) -> Bool {
        guard let lease else { return false }
        return lease.ownerID == ownerID && lease.pool === pool && (other == nil || other?.lease === lease)
    }
}
