import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// TDD for the scroll-stall fix: image-path extraction must not re-run a
/// filesystem resolve for every token on every row evaluation — the resolved
/// result is memoized per (text, project root, limit) for a short TTL.
@Suite("Image path extraction cache — memoized, TTL-bounded")
struct ChatImagePathExtractionCacheTests {

    @Test("Same text resolves once within TTL")
    func sameTextResolvesOnce() {
        let existing = Set(["a.png", "c.png"])
        let cache = ChatImagePathExtractionCache(resolve: { token, _ in
            return existing.contains(token) ? "/proj/\(token)" : nil
        })
        let text = "a.png b.md c.png d.txt"
        let first = cache.extractedPaths(from: text, projectRoot: "/proj", limit: 6)
        let second = cache.extractedPaths(from: text, projectRoot: "/proj", limit: 6)
        #expect(first == ["/proj/a.png", "/proj/c.png"])
        #expect(second == first)
        #expect(cache.stats.resolves == 4, "повторный запрос не должен резолвить токены заново")
        #expect(cache.stats.hits >= 1)
    }

    @Test("Expired entry recomputes; unchanged result still returns")
    func expiredRecomputes() {
        let clock = Mutex(Date())
        let cache = ChatImagePathExtractionCache(ttl: 2, now: { clock.withLock { $0 } }, resolve: { token, _ in
            return token == "a.png" ? "/proj/a.png" : nil
        })
        let text = "a.png b.md"
        _ = cache.extractedPaths(from: text, projectRoot: "/proj", limit: 4)
        clock.withLock { $0 = $0.addingTimeInterval(10) }
        let paths = cache.extractedPaths(from: text, projectRoot: "/proj", limit: 4)
        #expect(paths == ["/proj/a.png"])
        #expect(cache.stats.resolves == 4, "истёкшая запись пересчитывается: 2 + 2 резолва")
        #expect(cache.stats.expired >= 1)
    }

    @Test("Different project roots are keyed separately")
    func projectRootKeyedSeparately() {
        let cache = ChatImagePathExtractionCache(resolve: { token, root in
            guard let root else { return nil }
            return URL(fileURLWithPath: root).appendingPathComponent(token).path
        })
        let text = "shot.png"
        let one = cache.extractedPaths(from: text, projectRoot: "/p1", limit: 2)
        let two = cache.extractedPaths(from: text, projectRoot: "/p2", limit: 2)
        #expect(one == ["/p1/shot.png"])
        #expect(two == ["/p2/shot.png"])
        #expect(cache.stats.resolves == 2)
    }

    @Test("Limit bounds the result set")
    func limitBindsResults() {
        let cache = ChatImagePathExtractionCache(resolve: { token, _ in
            token.hasSuffix(".png") ? "/p/\(token)" : nil
        })
        let paths = cache.extractedPaths(
            from: "a.png b.png c.png d.png",
            projectRoot: "/p",
            limit: 2
        )
        #expect(paths == ["/p/a.png", "/p/b.png"])
    }

    @Test("Parity with real extraction on a temp project")
    func parityWithRealExtraction() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("extract-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("x".utf8).write(to: root.appendingPathComponent("shot.png"))

        let cache = ChatImagePathExtractionCache()
        let paths = cache.extractedPaths(
            from: "Смотри shot.png и missing.png",
            projectRoot: root.path,
            limit: 6
        )
        #expect(paths == [root.appendingPathComponent("shot.png").path])
    }

    @Test("Concurrent cache fills do not queue the same key twice")
    func concurrentFillsDoNotPoisonEvictionOrder() {
        let arrivals = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let calls = Mutex<[String: Int]>([:])
        let cache = ChatImagePathExtractionCache(maxEntries: 2, resolve: { token, _ in
            let count = calls.withLock { counts in
                counts[token, default: 0] += 1
                return counts[token, default: 0]
            }
            if token == "a.png", count <= 2 {
                arrivals.signal()
                _ = release.wait(timeout: .now() + 10)
            }
            return "/p/\(token)"
        })
        let runFill: @Sendable () -> Void = {
            _ = cache.extractedPaths(from: "a.png", projectRoot: "/p", limit: 1)
        }
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group, execute: runFill)
        DispatchQueue.global().async(group: group, execute: runFill)
        let twoMisses = arrivals.wait(timeout: .now() + 5) == .success
            && arrivals.wait(timeout: .now() + 5) == .success
        release.signal()
        release.signal()
        #expect(group.wait(timeout: .now() + 5) == .success)
        #expect(twoMisses, "both requests must miss before either publishes")

        // B and C evict the original A. When A returns, its old queue entry
        // must not evict the new A instead of the oldest live entry B.
        for token in ["b.png", "c.png", "a.png", "a.png"] {
            #expect(cache.extractedPaths(from: token, projectRoot: "/p", limit: 1) == ["/p/\(token)"])
        }
        #expect(calls.withLock { $0["a.png"] } == 3)
        #expect(cache.stats.hits == 1)
    }

    @Test("Parallel reads satisfy the cache accounting invariant")
    func oneThousandConcurrentReadsHaveConsistentAccounting() {
        let cache = ChatImagePathExtractionCache(ttl: 60, resolve: { token, _ in "/p/\(token)" })
        let correct = Mutex(0)
        DispatchQueue.concurrentPerform(iterations: 1_000) { index in
            let token = "\(index % 32).png"
            if cache.extractedPaths(from: token, projectRoot: "/p", limit: 1) == ["/p/\(token)"] {
                correct.withLock { $0 += 1 }
            }
        }
        let stats = cache.stats
        #expect(correct.withLock { $0 } == 1_000)
        #expect(stats.hits + stats.misses == 1_000)
        #expect(stats.resolves == stats.misses)
        #expect(stats.evictions == 0)
    }
}
