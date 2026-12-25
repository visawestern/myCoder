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

    @Test("A single bounded pool releases only an exact scene's aged detached layouts")
    func sharedPoolOwnerAndAgeIsolation() throws {
        let pool = RenderedTextViewPool()
        let a = UUID(), b = UUID(), unknown = UUID()
        let profile = key("same synthetic profile")
        let now = ContinuousClock.now
        let aged = now.advanced(by: .seconds(-300))
        let recent = now.advanced(by: .seconds(-299))
        let oldA = PathClickTextView(), recentA = PathClickTextView(), attachedA = PathClickTextView()
        let oldB = PathClickTextView(), anonymous = PathClickTextView()
        let host = NSView(frame: .zero)

        pool.enqueue(oldA, key: profile, owner: a, returnedAt: aged)
        pool.enqueue(recentA, key: profile, owner: a, returnedAt: recent)
        pool.enqueue(attachedA, key: profile, owner: a, returnedAt: aged)
        pool.enqueue(oldB, key: profile, owner: b, returnedAt: aged)
        pool.enqueue(anonymous, key: profile, returnedAt: aged)
        host.addSubview(attachedA)
        expectOccupancy(pool, views: 5, profiles: 3)
        #expect(pool.occupancy(owner: a).views == 3)
        #expect(pool.occupancy(owner: b).views == 1)
        #expect(pool.releaseDetached(owner: unknown, returnedAtOrBefore: aged) == 0)

        // Equality at 300 detached seconds is eligible; 299 is not. The
        // caller owns all higher-level viewport/turn authorization.
        #expect(pool.releaseDetached(owner: a, returnedAtOrBefore: aged) == 1)
        expectOccupancy(pool, views: 4, profiles: 3)
        let aCounts = pool.occupancy(owner: a)
        #expect(aCounts.views == 2 && aCounts.profiles == 1 && aCounts.orderedProfiles == 1)
        #expect(pool.occupancy(owner: b).views == 1)
        #expect(attachedA.superview === host)
        #expect(pool.discards == 0 && pool.dequeues == 0 && pool.returns == 5)

        #expect(pool.dequeue(key: profile, owner: b) === oldB)
        #expect(pool.dequeue(key: profile) === anonymous)
        // The retained attached entry is discarded only by ordinary dequeue;
        // this cache never detaches it or returns it to another scene.
        #expect(pool.dequeue(key: profile, owner: a) === recentA)
        #expect(pool.dequeue(key: profile, owner: a) == nil)
        #expect(pool.discards == 1 && attachedA.superview === host)
        expectOccupancy(pool, views: 0, profiles: 0)

        // Ownership partitions do not multiply the existing capacity budget.
        for index in 0...RenderedTextViewPool.maxCachedViews {
            let owner = index.isMultiple(of: 2) ? a : b
            pool.enqueue(PathClickTextView(), key: key("capacity \(index)"), owner: owner, returnedAt: aged)
        }
        #expect(pool.occupancy.views == RenderedTextViewPool.maxCachedViews)
        #expect(pool.occupancy(owner: a).views + pool.occupancy(owner: b).views
                == RenderedTextViewPool.maxCachedViews)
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
