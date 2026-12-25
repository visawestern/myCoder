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

    /// A shared pool keeps one capacity budget across all mounted scenes.
    /// An unscoped caller keeps the original anonymous reuse behavior.
    private struct BucketKey: Hashable {
        let renderKey: MarkdownAttributedStringBuilder.RenderKey
        let owner: UUID?
    }

    private struct Entry {
        let view: PathClickTextView
        let returnedAt: ContinuousClock.Instant
        let rowReceipt: PassiveTextPoolRowReceipt?
    }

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
        guard !display.chatID.isEmpty, !authorizedMessageIDs.isEmpty else { return 0 }
        return releaseDetached(owner: display.windowID, cutoff: cutoff) { entry in
            guard let receipt = entry.rowReceipt, receipt.display == display else { return false }
            return authorizedMessageIDs.contains(receipt.messageID)
        }
    }

    /// - Input: scene owner, detached cutoff and a synchronous eligibility predicate.
    /// - Output: number of removed layouts; updates both bucket and FIFO accounting.
    /// - What: removes only detached entries, never reparenting or mutating a view.
    /// - Dependencies: available, keyOrder and replaceBucket.
    private func releaseDetached(
        owner: UUID, cutoff: ContinuousClock.Instant, matching matches: (Entry) -> Bool
    ) -> Int {
        var released = 0
        for key in keyOrder.filter({ $0.owner == owner }) {
            guard let entries = available[key] else { continue }
            let retained = entries.filter { entry in
                entry.returnedAt > cutoff || entry.view.superview != nil || entry.view.window != nil
                    || !matches(entry)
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
    package func dequeue(key: MarkdownAttributedStringBuilder.RenderKey, owner: UUID? = nil) -> PathClickTextView? {
        let bucket = BucketKey(renderKey: key, owner: owner)
        guard var views = available[bucket], !views.isEmpty else { return nil }
        while let entry = views.popLast() {
            let candidate = entry.view
            // Every popped view leaves this pool, even if it has become attached.
            totalCached -= 1
            guard candidate.superview == nil, candidate.window == nil else {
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
        guard view.superview == nil, view.window == nil else {
            discards += 1
            return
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
        available[bucket, default: []].append(Entry(view: view, returnedAt: returnedAt, rowReceipt: receipt))
        totalCached += 1
        returns += 1
    }

    /// Полностью очистить пул (тесты/выход).
    /// - Input: нет
    /// - Output: нет
    /// - What: Полностью очистить пул (тесты/выход).
    /// - Dependencies: нет
    package func reset() {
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
