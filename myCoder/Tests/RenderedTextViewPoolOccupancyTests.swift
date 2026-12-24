import AppKit
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Only detached synthetic TextKit views and an explicit render profile.
/// This suite never loads application settings, a chat, or a database.
@MainActor
@Suite("Rendered text view pool occupancy")
struct RenderedTextViewPoolOccupancyTests {
    private func key(_ text: String) -> MarkdownAttributedStringBuilder.RenderKey {
        // Construct directly so the implicit live-theme lookup is never used.
        MarkdownAttributedStringBuilder.RenderKey(
            text: text, fontSize: 14, textColorRGBA: 0xFFFFFFFF, isLight: false,
            lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true,
            appTheme: .dark
        )
    }

    private func expectOccupancy(_ pool: RenderedTextViewPool, views: Int, profiles: Int) {
        let counts = pool.occupancy
        #expect(counts.views == views)
        #expect(counts.profiles == profiles)
        #expect(counts.orderedProfiles == profiles)
    }

    @Test("Depleted keys do not accumulate during more than one full-capacity cycle")
    func uniqueKeyChurn() throws {
        let pool = RenderedTextViewPool()
        let view = PathClickTextView()
        let body = String(repeating: "synthetic content α🙂 ", count: 128)
        let count = RenderedTextViewPool.maxCachedViews * 2 + 1
        for index in 0..<count {
            let profile = key("\(index): \(body)")
            pool.enqueue(view, key: profile)
            try #require(pool.dequeue(key: profile) === view)
        }
        // At most one view was ever retained; no capacity eviction could
        // sweep the leaked empty dictionary/FIFO keys for us.
        expectOccupancy(pool, views: 0, profiles: 0)
        #expect(pool.returns == count)
        #expect(pool.dequeues == count)
    }

    @Test("Removing the last view forgets only its key and keeps other buckets")
    func partialAndLastDequeue() {
        let pool = RenderedTextViewPool()
        let first = key("first fixture"), second = key("second fixture")
        let a = PathClickTextView(), b = PathClickTextView(), c = PathClickTextView()

        pool.enqueue(a, key: first)
        pool.enqueue(b, key: first)
        pool.enqueue(c, key: second)
        expectOccupancy(pool, views: 3, profiles: 2)
        #expect(pool.dequeue(key: first) === b)
        expectOccupancy(pool, views: 2, profiles: 2)
        #expect(pool.dequeue(key: first) === a)
        expectOccupancy(pool, views: 1, profiles: 1)
        #expect(pool.dequeue(key: first) == nil)
        pool.enqueue(a, key: first)
        expectOccupancy(pool, views: 2, profiles: 2)
        #expect(pool.dequeue(key: second) === c)
        #expect(pool.dequeue(key: first) === a)
        expectOccupancy(pool, views: 0, profiles: 0)
    }

    @Test("A pooled view that becomes attached is discarded and removed from accounting")
    func staleAttachedEntries() {
        let pool = RenderedTextViewPool()
        let profile = key("stale fixture")
        let ready = PathClickTextView()
        let attached = PathClickTextView()
        let attachedOnly = PathClickTextView()
        let detachedHost = NSView(frame: .zero)

        pool.enqueue(ready, key: profile)
        pool.enqueue(attached, key: profile)
        detachedHost.addSubview(attached)
        // Skip the stale last entry, then return the valid one.
        #expect(pool.dequeue(key: profile) === ready)
        #expect(pool.discards == 1)
        #expect(attached.superview === detachedHost)
        expectOccupancy(pool, views: 0, profiles: 0)

        pool.enqueue(attachedOnly, key: profile)
        detachedHost.addSubview(attachedOnly)
        // All-invalid path must release the bucket and count, too.
        #expect(pool.dequeue(key: profile) == nil)
        #expect(pool.discards == 2)
        #expect(attachedOnly.superview === detachedHost)
        #expect(pool.dequeues == 1)
        expectOccupancy(pool, views: 0, profiles: 0)
    }
}
