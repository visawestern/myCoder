import Foundation
import Testing
import MyCoderUI

@Suite("Isolated highlight cache concurrency")
struct CodeHighlightCacheConcurrencyTests {
    @Test("A miss finishing after a reset cannot populate the new generation")
    func oldMissDoesNotRefillResetCache() {
        let cache = CodeHighlightCache(capacity: 2)
        let key = CodeHighlightKey(code: "value", language: "swift", palette: "test")
        let old = AttributedString("old")
        let fresh = AttributedString("new")

        let result = cache.value(for: key) {
            // The builder runs outside the lock. Reset here deterministically
            // reproduces the lookup -> reset -> old-build completion order.
            cache.reset()
            return old
        }

        #expect(result == old)
        #expect(cache.builds == 0)
        #expect(cache.hits == 0)
        #expect(cache.value(for: key) { fresh } == fresh)
        #expect(cache.builds == 1)
        #expect(cache.value(for: key) { old } == fresh)
        #expect(cache.hits == 1)
    }

    @Test("A cache hit refreshes recency and only the least recent key is evicted")
    func hitRefreshesRecency() {
        let cache = CodeHighlightCache(capacity: 2)
        let keys = ["a", "b", "c"].map { CodeHighlightKey(code: $0, language: "swift", palette: "test") }
        for key in keys.prefix(2) {
            _ = cache.value(for: key) { AttributedString(key.code) }
        }
        _ = cache.value(for: keys[0]) { AttributedString("unused") }
        _ = cache.value(for: keys[2]) { AttributedString("c") }

        #expect(cache.value(for: keys[0]) { AttributedString("not a") } == AttributedString("a"))
        #expect(cache.value(for: keys[1]) { AttributedString("new b") } == AttributedString("new b"))
        #expect(cache.hits == 2)
        #expect(cache.builds == 4)
    }

    @Test("Parallel reads of cached entries preserve the values and exact counters")
    func parallelHitsDoNotLoseUpdates() {
        let cache = CodeHighlightCache(capacity: 4)
        let key = CodeHighlightKey(code: "value", language: "swift", palette: "test")
        let expected = AttributedString("cached")
        _ = cache.value(for: key) { expected }

        DispatchQueue.concurrentPerform(iterations: 1_000) { _ in
            #expect(cache.value(for: key) { AttributedString("unexpected miss") } == expected)
        }

        #expect(cache.hits == 1_000)
        #expect(cache.builds == 1)
    }
}
