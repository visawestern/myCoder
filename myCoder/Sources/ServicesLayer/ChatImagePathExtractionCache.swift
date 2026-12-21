import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Live counters of the extraction cache (tests assert no repeated work).
package struct ChatImagePathExtractionStats: Sendable {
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
package final class ChatImagePathExtractionCache: Sendable {

    package struct Key: Hashable, Sendable {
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

    private struct State {
        var entries: [Key: Entry] = [:]
        var order: [Key] = []
        var stats = ChatImagePathExtractionStats()
    }

    private let ttl: TimeInterval
    private let maxEntries: Int
    private let now: @Sendable () -> Date
    private let resolve: @Sendable (String, String?) -> String?
    private let state = Mutex(State())

    package var stats: ChatImagePathExtractionStats {
        state.withLock { $0.stats }
    }

    /// Свой экземпляр у каждого `AppEnvironment` и у каждого теста.
    /// Настройки и зависимости после инициализации не меняются.
    package init(
        ttl: TimeInterval = 3.0,
        maxEntries: Int = 64,
        now: @escaping @Sendable () -> Date = { Date() },
        resolve: @escaping @Sendable (String, String?) -> String? = {
            ChatFileOpenLogic.resolveFilePath($0, projectRoot: $1)
        }
    ) {
        self.ttl = ttl
        self.maxEntries = max(0, maxEntries)
        self.now = now
        self.resolve = resolve
    }

    /// Extracted image paths for `text`, cached by (text, project root, limit).
    /// - Input: `text` — String, `projectRoot` — String?, `limit` — Int
    /// - Output: [String]
    /// - What: Extracted image paths for `text`, cached by (text, project root, limit).
    /// - Dependencies: `Key`, `ChatImagePathLogic.resolvedPaths`, `Entry`
    package func extractedPaths(from text: String, projectRoot: String?, limit: Int) -> [String] {
        let key = Key(text: text, projectRoot: projectRoot, limit: limit)
        let cutoff = now().addingTimeInterval(-ttl)
        let cachedPaths = state.withLock { current -> [String]? in
            for (key, entry) in current.entries where entry.createdAt < cutoff {
                current.entries.removeValue(forKey: key)
                if let index = current.order.firstIndex(of: key) {
                    current.order.remove(at: index)
                }
                current.stats.expired += 1
            }
            guard let entry = current.entries[key] else { return nil }
            current.stats.hits += 1
            return entry.paths
        }
        if let cachedPaths { return cachedPaths }

        // Файловый ввод-вывод и внедрённые зависимости вне блокировки.
        var resolvedCount = 0
        let paths = ChatImagePathLogic.resolvedPaths(
            in: text,
            projectRoot: projectRoot,
            limit: limit
        ) { token in
            resolvedCount += 1
            return resolve(token, projectRoot)
        }

        let entry = Entry(paths: paths, createdAt: now())
        state.withLock { current in
            current.stats.resolves += resolvedCount
            current.stats.misses += 1
            guard maxEntries > 0 else { return }
            // Конкурирующие промахи могут завершиться для одного ключа.
            // В очереди вытеснения ключу соответствует только одна запись.
            if current.entries.updateValue(entry, forKey: key) == nil {
                current.order.append(key)
            }
            while current.entries.count > maxEntries {
                let victim = current.order.removeFirst()
                current.entries.removeValue(forKey: victim)
                current.stats.evictions += 1
            }
        }
        return paths
    }

    /// Clear state (tests).
    /// - Input: нет.
    /// - Output: нет.
    /// - What: очищает кэш, порядок и статистику под Mutex (для тестов).
    /// - Dependencies: `State`.
    package func resetForTesting() {
        state.withLock { $0 = State() }
    }
}
