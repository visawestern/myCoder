import AppKit
import Foundation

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
package struct ChatImageFileIdentity: Equatable {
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
package struct ChatThumbnailStats {
    package var hits = 0          // served from cache (fresh entry)
    package var refreshes = 0     // served from cache after TTL, file unchanged
    package var misses = 0        // no usable entry → load scheduled
    package var loads = 0         // actual file loads
    package var scalings = 0      // actual downscale calls
    package var stores = 0        // entries inserted
    package var evictions = 0     // LRU drops
    package var emptyReturns = 0  // loader returned nil
}

/// Immutable hand-off for an AppKit image created and consumed on macOS 13.
/// NSImage gained a formal Sendable conformance only in macOS 14; the wrapper
/// crosses only task boundaries and the image is treated as immutable.
/// Неизменяемая обёртка NSImage для отправки между изоляциями: поле let, мутаций нет; само изображение рисуется только потребителем (Phase 4.3).
package struct AppImageSendableBox: @unchecked Sendable {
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
package final class ChatThumbnailCache {
    package static let shared = ChatThumbnailCache()

    package struct Key: Hashable {
        package let path: String
        package let side: CGFloat

        package init(path: String, side: CGFloat) {
            self.path = path
            self.side = side
        }
    }

    private struct Entry {
        package let image: NSImage
        package let identity: ChatImageFileIdentity
        package var createdAt: Date
    }

    /// Maximum cached entries before LRU eviction.
    package var maxEntries = 128
    /// How long a cached entry is trusted without re-statting the file.
    package var ttl: TimeInterval = 2.0
    /// Injectable clock (tests advance it to exercise TTL expiry).
    package var now: () -> Date = { Date() }
    /// Injectable image loader — production reads from disk.
    package var loader: (String) -> NSImage? = { NSImage(contentsOfFile: $0) }
    /// Injectable scaler — production uses `ChatThumbnailScaler`.
    package var scaler: (NSImage, CGFloat) -> NSImage? = {
        ChatThumbnailScaler.scaled(image: $0, toMaximumSide: $1)
    }

    private(set) var stats = ChatThumbnailStats()

    /// Identity wrapper so in-flight loads can be compared by reference and
    /// removed by the awaiter that owns them (Task itself is a value type).
    private final class PendingLoad {
        package let task: Task<AppImageSendableBox, Never>
        package init(_ task: Task<AppImageSendableBox, Never>) { self.task = task }
    }

    private var cache: [Key: Entry] = [:]
    private var order: [Key] = []
    private var inFlight: [Key: PendingLoad] = [:]
    private let lock = NSLock()

    /// Keeps lock/unlock in synchronous code so async callers never hold a
    /// lock across an await or trigger Swift 6's async-lock diagnostics.
    /// - Input: нет
    /// - Output: нет
    /// - What: Keeps lock/unlock in synchronous code so async callers never hold a lock across an await or trigger Swift 6's async-lock diagnostics.
    /// - Dependencies: нет
    private func synchronized<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    /// Internal so tests can create isolated instances; production uses `shared`.
    package init() {}

    /// Synchronous peek: cached image for the path/side if a fresh entry
    /// exists. Never loads. Used by tests and by the async path as a fast
    /// first hit.
    /// - Input: `path` — String, `side` — CGFloat
    /// - Output: NSImage?
    /// - What: Synchronous peek: cached image for the path/side if a fresh entry exists. Never loads. Used by tests and by the async path as a fast first hit.
    /// - Dependencies: `NSImage`, `Key`, `ChatImageFileIdentityLogic.identity`
    package func cachedThumbnail(for path: String, side: CGFloat) -> NSImage? {
        let key = Key(path: path, side: side)
        return synchronized {
            guard var entry = cache[key] else {
                stats.misses += 1
                return nil
            }
            let age = now().timeIntervalSince(entry.createdAt)
            if age <= ttl {
                stats.hits += 1
                return entry.image
            }
            // Expired: refresh without reloading when the file is unchanged.
            guard let identity = ChatImageFileIdentityLogic.identity(for: path),
                  identity == entry.identity else {
                stats.misses += 1
                return nil
            }
            entry.createdAt = now()
            cache[key] = entry
            stats.refreshes += 1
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
        let request = synchronized { () -> (pending: PendingLoad, isOwner: Bool) in
            if let existing = inFlight[key] {
                return (existing, false)
            }
            let task = Task.detached(priority: .utility) { [weak self] () -> AppImageSendableBox in
                guard let self else { return AppImageSendableBox(nil) }
                guard let loaded = loader(path) else {
                    self.synchronized { self.stats.emptyReturns += 1 }
                    return AppImageSendableBox(nil)
                }
                self.synchronized { self.stats.scalings += 1 }
                return AppImageSendableBox(scaler(loaded, side))
            }
            let pending = PendingLoad(task)
            inFlight[key] = pending
            return (pending, true)
        }
        if !request.isOwner {
            let box = await request.pending.task.value
            return box.image
        }

        let box = await request.pending.task.value
        synchronized {
            if inFlight[key] === request.pending {
                inFlight.removeValue(forKey: key)
            }
        }
        if let image = box.image {
            store(image: image, key: key)
        }
        return box.image
    }

    /// Insert a decoded thumbnail, evicting the oldest entry past `maxEntries`.
    /// An existing entry is replaced: it can only be there when it went stale
    /// (the file changed), and keeping it made every later request reload
    /// the file without ever caching the new image (audit 2026-12-11, F52).
    /// - Input: `image` — NSImage, `key` — Key
    /// - Output: нет
    /// - What: Insert a decoded thumbnail, evicting the oldest entry past `maxEntries`. An existing entry is replaced: it can only be there when it went stale (the file changed), and keeping it made every later request reload the file without ever caching the new image (audit 2026-12-11, F52).
    /// - Dependencies: `NSImage`, `Key`, `ChatImageFileIdentityLogic.identity`, `Entry`
    private func store(image: NSImage, key: Key) {
        synchronized {
            guard let identity = ChatImageFileIdentityLogic.identity(for: key.path) else { return }
            if cache[key] != nil {
                order.removeAll { $0 == key }
            }
            cache[key] = Entry(image: image, identity: identity, createdAt: now())
            order.append(key)
            stats.stores += 1
            while cache.count > maxEntries, order.count > 1 {
                let victim = order.removeFirst()
                if cache.removeValue(forKey: victim) != nil {
                    stats.evictions += 1
                }
            }
        }
    }

    /// Clear state (tests).
    /// - Input: нет
    /// - Output: нет
    /// - What: Clear state (tests).
    /// - Dependencies: `ChatThumbnailStats`
    package func resetForTesting() {
        synchronized {
            cache.removeAll()
            order.removeAll()
            inFlight.removeAll()
            stats = ChatThumbnailStats()
        }
    }
}
