import AppKit
import Foundation
import ImageIO

import MyCoderCore
import MyCoderStorage
/// Live counters of the base64 decode cache (tests assert no repeated work).
package struct ChatBase64ImageStats {
    package var hits = 0
    package var decodes = 0
    package var stores = 0
    package var evictions = 0
}

/// Memoized, bounded cache of decoded message attachments (base64 payloads).
///
/// Input: a base64 image payload.
/// Output: the decoded `NSImage`, or nil for undecodable payloads.
/// Purpose: fixing the scroll stall — `TappableChatImage` decoded `Data`
/// + `NSImage(data:)` on the main thread every time a lazy row
/// re-materialized. Identical payloads are decoded once and reused.
/// Dependencies: injectable `decode` (production uses `Data`/`NSImage`).
package final class ChatBase64ImageCache {
    package static let shared = ChatBase64ImageCache()

    /// Maximum cached images before LRU eviction.
    package var maxEntries = 96
    /// Injectable decoder — production decodes base64 → NSImage.
    /// Inline rows display at most ~300×200pt (600×400px @2x), so the
    /// production decode produces a 600px thumbnail instead of the full
    /// bitmap; the full-size decode happens only in the preview sheet
    /// (owner 2026-12-12: opening a chat must not decode every attachment).
    package var decode: (String) -> NSImage? = { payload in
        guard let data = Data(base64Encoded: payload) else { return nil }
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, [
               kCGImageSourceCreateThumbnailFromImageAlways: true,
               kCGImageSourceCreateThumbnailWithTransform: true,
               kCGImageSourceThumbnailMaxPixelSize: 600
           ] as CFDictionary) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return NSImage(data: data)
    }

    private(set) var stats = ChatBase64ImageStats()

    private var cache: [String: NSImage] = [:]
    private var order: [String] = []
    private let lock = NSLock()

    /// Internal so tests can create isolated instances; production uses `shared`.
    package init() {}

    /// Decoded image for `base64`, cached by the exact payload string.
    /// - Input: `base64` — String
    /// - Output: NSImage?
    /// - What: Decoded image for `base64`, cached by the exact payload string.
    /// - Dependencies: `NSImage`
    package func image(forBase64 base64: String) -> NSImage? {
        lock.lock()
        if let hit = cache[base64] {
            stats.hits += 1
            lock.unlock()
            return hit
        }
        lock.unlock()

        guard let image = decode(base64) else { return nil }

        lock.lock()
        defer { lock.unlock() }
        if cache[base64] == nil {
            cache[base64] = image
            order.append(base64)
            stats.decodes += 1
            stats.stores += 1
            while cache.count > maxEntries, order.count > 1 {
                let victim = order.removeFirst()
                if cache.removeValue(forKey: victim) != nil {
                    stats.evictions += 1
                }
            }
        }
        return image
    }

    /// Clear state (tests).
    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэш, порядок и статистику под lock (для тестов).
    /// - Dependencies: `lock`, `cache`, `order`, `ChatBase64ImageStats`.
    package func resetForTesting() {
        lock.lock()
        cache.removeAll()
        order.removeAll()
        stats = ChatBase64ImageStats()
        lock.unlock()
    }
}
