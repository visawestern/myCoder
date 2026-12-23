import AppKit
import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// File identity used to detect whether an image file changed on disk.
///
/// Input: an absolute path.
/// Output: a stable description of the file's current bytes (size + mtime),
/// or nil when the file cannot be read.
/// Purpose: the thumbnail cache can serve a cached decode only while the file
/// is unchanged; comparing identity avoids re-decoding untouched files.
/// Dependencies: `FileManager`.
package struct ChatImageFileIdentity: Equatable, Sendable {
    package let path: String
    package let size: Int64
    package let modified: TimeInterval

    package init(path: String, size: Int64, modified: TimeInterval) {
        self.path = path
        self.size = size
        self.modified = modified
    }
}

/// Identity computation for image files (pure, disk-only).
package enum ChatImageFileIdentityLogic {
    /// Current identity of the file at `path`, or nil when unreadable.
    /// - Input: `path` — String
    /// - Output: ChatImageFileIdentity?
    /// - What: Current identity of the file at `path`, or nil when unreadable.
    /// - Dependencies: `ChatImageFileIdentity`, `FileManager.default`
    package static func identity(for path: String) -> ChatImageFileIdentity? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64,
              let modified = attrs[.modificationDate] as? Date else {
            return nil
        }
        return ChatImageFileIdentity(path: path, size: size, modified: modified.timeIntervalSince1970)
    }
}

/// Downscaling of an image to a maximum side (pure, no UI).
///
/// Input: an image and a maximum side in points.
/// Output: a new image whose larger dimension is at most `side` (aspect kept),
/// or the original when it already fits, or nil for an empty image.
/// Purpose: thumbnails are small (≤150 pt); decoding and storing the full image
/// would waste memory and stall rendering, so previews are scaled once.
/// Dependencies: `CGContext` (no AppKit drawing context needed — headless-safe).
package enum ChatThumbnailScaler {
    /// - Input: `image`; `side` — максимальная сторона.
    /// - Output: уменьшенное изображение или nil для пустого/невалидного.
    /// - What: сохраняет пропорции и не увеличивает исходник.
    /// - Dependencies: AppKit (`NSImage`).
    package static func scaled(image: NSImage, toMaximumSide side: CGFloat) -> NSImage? {
        let size = image.size
        guard size.width > 0, size.height > 0, side > 0 else { return nil }
        let maxDimension = max(size.width, size.height)
        guard maxDimension > side else { return image }
        let factor = side / maxDimension
        let targetWidth = max(1, Int((size.width * factor).rounded()))
        let targetHeight = max(1, Int((size.height * factor).rounded()))
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(
                  data: nil,
                  width: targetWidth,
                  height: targetHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ),
              let output = (ctx.draw(source, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)),
                            ctx.makeImage()).1 else {
            return nil
        }
        return NSImage(cgImage: output, size: NSSize(width: targetWidth, height: targetHeight))
    }
}

/// Live counters of the thumbnail store (tests assert no repeated work).
package struct ChatThumbnailStats: Sendable {
    package var hits = 0          // served from cache (fresh entry)
    package var refreshes = 0     // served from cache after TTL, file unchanged
    package var misses = 0        // no usable entry → load scheduled
    package var loads = 0         // actual file loads
    package var scalings = 0      // actual downscale calls
    package var stores = 0        // entries inserted
    package var evictions = 0     // LRU drops
    package var emptyReturns = 0  // loader returned nil
}

/// Immutable hand-off for an AppKit image between isolation domains.
/// NSImage is formally Sendable since macOS 14 and the package targets
/// macOS 26, so the wrapper needs no `@unchecked` (книга, п. 4.2).
/// Неизменяемая обёртка NSImage для отправки между изоляциями: поле let, мутаций нет; само изображение рисуется только потребителем (Phase 4.3).
package struct AppImageSendableBox: Sendable {
    package let image: NSImage?

    package init(_ image: NSImage?) {
        self.image = image
    }
}

/// Memoized, off-main, bounded thumbnail store for chat inline image previews.
///
/// Input: an absolute image path and a desired maximum side.
/// Output: a scaled thumbnail, loaded off the main thread.
/// Purpose: fixing the scroll stall — `NSImage(contentsOfFile:)` inside a row
/// body decoded full images on the main thread every time a lazy row
/// re-materialized. This store loads/scales once per unchanged file and
/// reuses the result while the row reappears.
/// Dependencies: `ChatImageFileIdentityLogic` (file identity), `ChatThumbnailScaler`.
package final class ChatThumbnailCache: Sendable {

    package struct Key: Hashable, Sendable {
        package let path: String
        package let side: CGFloat

        package init(path: String, side: CGFloat) {
            self.path = path
            self.side = side
        }
    }

    // Reference equality lets a filesystem probe validate the exact entry
    // it observed before releasing the state lock.
    private final class Entry: Sendable {
        let image: NSImage
        let identity: ChatImageFileIdentity
        let createdAt: Date

        init(image: NSImage, identity: ChatImageFileIdentity, createdAt: Date) {
            self.image = image
            self.identity = identity
            self.createdAt = createdAt
        }
    }

    private let maxEntries: Int
    private let ttl: TimeInterval
    private let now: @Sendable () -> Date
    private let loader: @Sendable (String) -> NSImage?
    private let scaler: @Sendable (NSImage, CGFloat) -> NSImage?

    /// Reference identity lets only the owning awaiter retire an in-flight task.
    private final class PendingLoad: Sendable {
        let task: Task<AppImageSendableBox, Never>
        init(_ task: Task<AppImageSendableBox, Never>) { self.task = task }
    }

    private struct State: Sendable {
        var stats = ChatThumbnailStats()
        var cache: [Key: Entry] = [:]
        var order: [Key] = []
        var inFlight: [Key: PendingLoad] = [:]
    }

    private let state = Mutex(State())
    package var stats: ChatThumbnailStats { state.withLock { $0.stats } }

    package init(
        maxEntries: Int = 128,
        ttl: TimeInterval = 2.0,
        now: @escaping @Sendable () -> Date = { Date() },
        loader: @escaping @Sendable (String) -> NSImage? = { NSImage(contentsOfFile: $0) },
        scaler: @escaping @Sendable (NSImage, CGFloat) -> NSImage? = { image, side in
            ChatThumbnailScaler.scaled(image: image, toMaximumSide: side)
        }
    ) {
        self.maxEntries = maxEntries
        self.ttl = ttl
        self.now = now
        self.loader = loader
        self.scaler = scaler
    }

    private enum Lookup {
        case cached(NSImage)
        case missing
        case pending(PendingLoad, isOwner: Bool)
    }

    private enum Probe {
        case resolved(Lookup)
        case expired(Entry)
    }

    /// - Input: path and requested maximum side.
    /// - Output: cached image if usable, otherwise nil.
    /// - What: Peeks at the cache without reserving a load.
    /// - Dependencies: lookup.
    package func cachedThumbnail(for path: String, side: CGFloat) -> NSImage? {
        if case .cached(let image) = lookup(Key(path: path, side: side), loadIfMissing: false) {
            return image
        }
        return nil
    }

    /// - Input: path and requested maximum side.
    /// - Output: cached or off-main decoded image, or nil.
    /// - What: Shares pending work and publishes only the current owner's result.
    /// - Dependencies: lookup, ChatImageFileIdentityLogic, store.
    package func thumbnail(for path: String, side: CGFloat) async -> NSImage? {
        let key = Key(path: path, side: side)
        let pending: PendingLoad
        let isOwner: Bool
        switch lookup(key, loadIfMissing: true) {
        case .cached(let image): return image
        case .missing: return nil
        case .pending(let request, let ownsRequest):
            pending = request
            isOwner = ownsRequest
        }

        let box = await pending.task.value
        guard isOwner else { return box.image }
        let identity = box.image == nil ? nil : ChatImageFileIdentityLogic.identity(for: key.path)
        let createdAt = identity.map { _ in now() }
        state.withLock { state in
            // A reset can retire this request while its detached load is running.
            // Only the still-current owner can publish its image.
            guard state.inFlight[key] === pending else { return }
            state.inFlight.removeValue(forKey: key)
            if let image = box.image, let identity, let createdAt {
                store(image: image, identity: identity, key: key, createdAt: createdAt, state: &state)
            }
        }
        return box.image
    }

    /// - Input: thumbnail key and whether a miss may reserve a decode.
    /// - Output: cached image, missing, or the existing/new pending decode.
    /// - What: Resolves cache state and missing-work reservation atomically; probes expired file identity outside the lock.
    /// - Dependencies: State, ChatImageFileIdentityLogic, resolveMiss.
    private func lookup(_ key: Key, loadIfMissing: Bool) -> Lookup {
        while true {
            let checkedAt = now()
            let probe = state.withLock { state -> Probe in
                guard let entry = state.cache[key] else {
                    return .resolved(resolveMiss(key, loadIfMissing: loadIfMissing, state: &state))
                }
                if checkedAt.timeIntervalSince(entry.createdAt) <= ttl {
                    state.stats.hits += 1
                    return .resolved(.cached(entry.image))
                }
                return .expired(entry)
            }
            switch probe {
            case .resolved(let result):
                return result
            case .expired(let entry):
                let identity = ChatImageFileIdentityLogic.identity(for: key.path)
                let refreshedAt = now()
                let result = state.withLock { state -> Lookup? in
                    guard state.cache[key] === entry else { return nil }
                    guard identity == entry.identity else {
                        // Retire the rejected entry before exposing replacement work.
                        // An older probe cannot refresh it, even if a decode fails.
                        state.cache.removeValue(forKey: key)
                        state.order.removeAll { $0 == key }
                        return resolveMiss(key, loadIfMissing: loadIfMissing, state: &state)
                    }
                    state.cache[key] = Entry(image: entry.image, identity: entry.identity, createdAt: refreshedAt)
                    state.stats.refreshes += 1
                    return .cached(entry.image)
                }
                if let result { return result }
                // A refresh, reset, eviction or load published while stat ran.
                // Re-assess the current entry before scheduling any work.
            }
        }
    }

    /// - Input: thumbnail key, permission to load, and the locked state.
    /// - Output: missing, an existing reservation, or a new reservation.
    /// - What: Accounts for misses and coalesces decodes while cache state is still validated.
    /// - Dependencies: PendingLoad, AppImageSendableBox, loader, scaler.
    private func resolveMiss(_ key: Key, loadIfMissing: Bool, state: inout State) -> Lookup {
        state.stats.misses += 1
        guard loadIfMissing else { return .missing }
        if let existing = state.inFlight[key] {
            return .pending(existing, isOwner: false)
        }
        let task = Task.detached(priority: .utility) { [weak self] () -> AppImageSendableBox in
            guard let self else { return AppImageSendableBox(nil) }
            guard let loaded = loader(key.path) else {
                self.state.withLock { $0.stats.emptyReturns += 1 }
                return AppImageSendableBox(nil)
            }
            self.state.withLock { $0.stats.scalings += 1 }
            return AppImageSendableBox(scaler(loaded, key.side))
        }
        let pending = PendingLoad(task)
        state.inFlight[key] = pending
        return .pending(pending, isOwner: true)
    }

    /// Insert a decoded thumbnail, evicting the oldest entry past `maxEntries`.
    /// An existing entry is replaced: it can only be there when it went stale
    /// (the file changed), and keeping it made every later request reload
    /// the file without ever caching the new image (audit 2026-12-11, F52).
    /// - Input: decoded image, its file identity, cache key, creation time and locked state.
    /// - Output: none.
    /// - What: Inserts or replaces the entry in the same transaction as retiring the load.
    /// - Dependencies: Entry.
    private func store(
        image: NSImage,
        identity: ChatImageFileIdentity,
        key: Key,
        createdAt: Date,
        state: inout State
    ) {
        if state.cache[key] != nil {
            state.order.removeAll { $0 == key }
        }
        state.cache[key] = Entry(image: image, identity: identity, createdAt: createdAt)
        state.order.append(key)
        state.stats.stores += 1
        while state.cache.count > maxEntries, state.order.count > 1 {
            let victim = state.order.removeFirst()
            if state.cache.removeValue(forKey: victim) != nil {
                state.stats.evictions += 1
            }
        }
    }

    /// Clear state (tests).
    /// - Input: нет
    /// - Output: нет
    /// - What: Clear state (tests).
    /// - Dependencies: `ChatThumbnailStats`
    package func resetForTesting() {
        state.withLock { state in
            state.cache.removeAll()
            state.order.removeAll()
            state.inFlight.removeAll()
            state.stats = ChatThumbnailStats()
        }
    }
}
