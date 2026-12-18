import Foundation

import MyCoderCore
import MyCoderStorage
/// Live counters of the extraction cache (tests assert no repeated work).
package struct ChatImagePathExtractionStats {
    package var hits = 0
    package var misses = 0
    package var resolves = 0
    package var expired = 0
    package var evictions = 0
}

/// Memoized, TTL-bounded cache of image-path extraction results.
///
/// Input: message text, project root, result limit.
/// Output: the same ordered, deduplicated absolute image paths that a fresh
/// extraction would produce — but only re-running the filesystem resolver when
/// the entry is absent or expired.
/// Purpose: fixing the scroll stall — `ChatImagePathLogic.extractImagePaths`
/// resolved every whitespace token against the filesystem on the main thread
/// on every row evaluation. Repeated evaluations of the same text are now a
/// dictionary hit for a short TTL.
/// Dependencies: injectable `resolve` (production: `ChatFileOpenLogic.resolveFilePath`).
package final class ChatImagePathExtractionCache {
    package static let shared = ChatImagePathExtractionCache()

    package struct Key: Hashable {
        package let text: String
        package let projectRoot: String?
        package let limit: Int

        package init(text: String, projectRoot: String? = nil, limit: Int) {
            self.text = text
            self.projectRoot = projectRoot
            self.limit = limit
        }
    }

    private struct Entry {
        package let paths: [String]
        package let createdAt: Date
    }

    /// How long a cached result is trusted without re-resolution.
    package var ttl: TimeInterval = 3.0
    /// Maximum cached entries before LRU eviction.
    package var maxEntries = 64
    /// Injectable clock (tests advance it to exercise TTL expiry).
    package var now: () -> Date = { Date() }
    /// Injectable token resolver — production uses the real filesystem.
    package var resolve: (String, String?) -> String? = {
        ChatFileOpenLogic.resolveFilePath($0, projectRoot: $1)
    }

    private(set) var stats = ChatImagePathExtractionStats()

    private var cache: [Key: Entry] = [:]
    private var order: [Key] = []
    private let lock = NSLock()

    /// Internal so tests can create isolated instances; production uses `shared`.
    package init() {}

    /// Extracted image paths for `text`, cached by (text, project root, limit).
    /// - Input: `text` — String, `projectRoot` — String?, `limit` — Int
    /// - Output: [String]
    /// - What: Extracted image paths for `text`, cached by (text, project root, limit).
    /// - Dependencies: `Key`, `ChatImagePathLogic.resolvedPaths`, `Entry`
    package func extractedPaths(from text: String, projectRoot: String?, limit: Int) -> [String] {
        let key = Key(text: text, projectRoot: projectRoot, limit: limit)
        lock.lock()
        stats.expired += pruneExpiredLocked()
        if let entry = cache[key], now().timeIntervalSince(entry.createdAt) <= ttl {
            stats.hits += 1
            lock.unlock()
            return entry.paths
        }
        lock.unlock()

        var resolvedCount = 0
        let paths = ChatImagePathLogic.resolvedPaths(
            in: text,
            projectRoot: projectRoot,
            limit: limit
        ) { token in
            resolvedCount += 1
            return resolve(token, projectRoot)
        }

        lock.lock()
        stats.resolves += resolvedCount
        stats.misses += 1
        cache[key] = Entry(paths: paths, createdAt: now())
        order.append(key)
        while cache.count > maxEntries, order.count > 1 {
            let victim = order.removeFirst()
            if cache.removeValue(forKey: victim) != nil {
                stats.evictions += 1
            }
        }
        lock.unlock()
        return paths
    }

    /// Drop expired entries (caller holds the lock). Returns how many were
    /// removed so the caller can count them in `stats`.
    /// - Input: нет
    /// - Output: Int
    /// - What: Drop expired entries (caller holds the lock). Returns how many were removed so the caller can count them in `stats`.
    /// - Dependencies: нет
    private func pruneExpiredLocked() -> Int {
        let cutoff = now().addingTimeInterval(-ttl)
        var removed = 0
        for (key, entry) in cache where entry.createdAt < cutoff {
            cache.removeValue(forKey: key)
            if let index = order.firstIndex(of: key) {
                order.remove(at: index)
            }
            removed += 1
        }
        return removed
    }

    /// Clear state (tests).
    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэш, порядок и статистику под lock (для тестов).
    /// - Dependencies: `lock`, `cache`, `order`, `ChatImagePathExtractionStats`.
    package func resetForTesting() {
        lock.lock()
        cache.removeAll()
        order.removeAll()
        stats = ChatImagePathExtractionStats()
        lock.unlock()
    }
}
