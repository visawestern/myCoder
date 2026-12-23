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

    private struct Entry: Sendable {
        package let image: NSImage
        package let identity: ChatImageFileIdentity
        package var createdAt: Date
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

    /// Synchronous peek: cached image for the path/side if a fresh entry
    /// exists. Never loads. Used by tests and by the async path as a fast
    /// first hit.
    /// - Input: `path` — String, `side` — CGFloat
    /// - Output: NSImage?
    /// - What: Synchronous peek: cached image for the path/side if a fresh entry exists. Never loads. Used by tests and by the async path as a fast first hit.
    /// - Dependencies: `NSImage`, `Key`, `ChatImageFileIdentityLogic.identity`
    package func cachedThumbnail(for path: String, side: CGFloat) -> NSImage? {
        let key = Key(path: path, side: side)
        return state.withLock { state in
            guard var entry = state.cache[key] else {
                state.stats.misses += 1
                return nil
            }
            let age = now().timeIntervalSince(entry.createdAt)
            if age <= ttl {
                state.stats.hits += 1
                return entry.image
            }
            // Expired: refresh without reloading when the file is unchanged.
            guard let identity = ChatImageFileIdentityLogic.identity(for: path),
                  identity == entry.identity else {
                state.stats.misses += 1
                return nil
            }
            entry.createdAt = now()
            state.cache[key] = entry
            state.stats.refreshes += 1
            return entry.image
        }
    }

    /// Async load (off-main) + cache. Deduplicates concurrent requests for the
    /// same key so one fast scroll does not decode the same file several times.
    /// - Input: `path` — String, `side` — CGFloat
    /// - Output: NSImage?
    /// - What: Async load (off-main) + cache. Deduplicates concurrent requests for the same key so one fast scroll does not decode the same file several times.
    /// - Dependencies: `NSImage`, `Key`, `PendingLoad`, `AppImageSendableBox`
    package func thumbnail(for path: String, side: CGFloat) async -> NSImage? {
        let key = Key(path: path, side: side)
        if let hit = cachedThumbnail(for: path, side: side) {
            return hit
        }
        let request = state.withLock { state -> (pending: PendingLoad, isOwner: Bool) in
            if let existing = state.inFlight[key] {
                return (existing, false)
            }
            let task = Task.detached(priority: .utility) { [weak self] () -> AppImageSendableBox in
                guard let self else { return AppImageSendableBox(nil) }
                guard let loaded = loader(path) else {
                    self.state.withLock { $0.stats.emptyReturns += 1 }
                    return AppImageSendableBox(nil)
                }
                self.state.withLock { $0.stats.scalings += 1 }
                return AppImageSendableBox(scaler(loaded, side))
            }
            let pending = PendingLoad(task)
            state.inFlight[key] = pending
            return (pending, true)
        }
        if !request.isOwner {
            let box = await request.pending.task.value
            return box.image
        }

        let box = await request.pending.task.value
        let identity = box.image == nil ? nil : ChatImageFileIdentityLogic.identity(for: key.path)
        state.withLock { state in
            // A reset can retire this request while its detached load is running.
            // Only the still-current owner can publish its image.
            guard state.inFlight[key] === request.pending else { return }
            state.inFlight.removeValue(forKey: key)
            if let image = box.image, let identity {
                store(image: image, identity: identity, key: key, state: &state)
            }
        }
        return box.image
    }

    /// Insert a decoded thumbnail, evicting the oldest entry past `maxEntries`.
    /// An existing entry is replaced: it can only be there when it went stale
    /// (the file changed), and keeping it made every later request reload
    /// the file without ever caching the new image (audit 2026-12-11, F52).
    /// - Input: decoded image, its file identity, cache key and locked state.
    /// - Output: none.
    /// - What: Inserts or replaces the entry in the same transaction as retiring the load.
    /// - Dependencies: Entry.
    private func store(image: NSImage, identity: ChatImageFileIdentity, key: Key, state: inout State) {
        if state.cache[key] != nil {
            state.order.removeAll { $0 == key }
        }
        state.cache[key] = Entry(image: image, identity: identity, createdAt: now())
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
