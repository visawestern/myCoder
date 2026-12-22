import Foundation
import Synchronization

/// Same source, fence language and effective colours reuse a highlighted value.
package struct CodeHighlightKey: Hashable, Sendable {
    package let code: String
    package let language: String
    package let palette: String

    package init(code: String, language: String, palette: String) {
        self.code = code
        self.language = language
        self.palette = palette
    }
}

/// Process-local LRU. Highlighting itself runs outside the lock.
package final class CodeHighlightCache: Sendable {
    private struct State {
        var generation = UUID()
        var entries: [CodeHighlightKey: AttributedString] = [:]
        var order: [CodeHighlightKey] = []
        var hits = 0
        var builds = 0

        /// - Input: a cached key.
        /// - Output: none.
        /// - What: moves the key to the most recently used position.
        /// - Dependencies: order.
        mutating func touch(_ key: CodeHighlightKey) {
            if let index = order.firstIndex(of: key) { order.remove(at: index) }
            order.append(key)
        }
    }

    private enum Lookup {
        case hit(AttributedString)
        case miss(generation: UUID)
    }

    private let state = Mutex(State())
    private let capacity: Int

    package init(capacity: Int) {
        self.capacity = max(0, capacity)
    }

    package var hits: Int { state.withLock { $0.hits } }
    package var builds: Int { state.withLock { $0.builds } }

    /// - Input: key and builder invoked only on a miss.
    /// - Output: the cached or newly highlighted value.
    /// - What: old work can return to its caller but cannot refill a reset cache.
    /// - Dependencies: State.touch, Mutex.withLock.
    package func value(for key: CodeHighlightKey, build: () -> AttributedString) -> AttributedString {
        let lookup = state.withLock { cache -> Lookup in
            guard let cached = cache.entries[key] else { return .miss(generation: cache.generation) }
            cache.hits += 1
            cache.touch(key)
            return .hit(cached)
        }
        switch lookup {
        case .hit(let cached):
            return cached
        case .miss(let generation):
            let result = build()
            state.withLock { cache in
                guard cache.generation == generation else { return }
                cache.builds += 1
                guard cache.entries[key] == nil, capacity > 0 else { return }
                cache.entries[key] = result
                cache.order.append(key)
                if cache.order.count > capacity {
                    cache.entries.removeValue(forKey: cache.order.removeFirst())
                }
            }
            return result
        }
    }

    /// - Input: none.
    /// - Output: none.
    /// - What: clears the cache and starts a generation that old misses cannot populate.
    /// - Dependencies: State, Mutex.withLock.
    package func reset() {
        state.withLock { $0 = State() }
    }
}
