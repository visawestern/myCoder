import AppKit
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Candidate acceptance test for the proposed passive scene lease API.
/// No actual workspace, system profile, provider, window or timer.
@MainActor
@Suite("Passive text pool scene lifetime")
struct PassiveTextPoolSceneLeaseTests {
    @Test("A destroyed scene rejects late returns and frees its entries without affecting another scene")
    func destroyedSceneRetiresOnlyItsOwnPoolEntries() async throws {
        let pool = RenderedTextViewPool()
        var first: PassiveTextPoolSceneLease? = pool.createSceneLease()
        let second = pool.createSceneLease()
        let firstID = try #require(first?.ownerID)
        let secondID = second.ownerID
        #expect(firstID != secondID)
        let firstReturn = try #require(first?.returnAuthorization)
        let secondReturn = second.returnAuthorization
        weak let retired = first

        let key = MarkdownAttributedStringBuilder.RenderKey(
            text: "same reconstructible layout", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
            isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark
        )
        pool.enqueue(PathClickTextView(), key: key, authorization: firstReturn)
        let otherView = PathClickTextView()
        pool.enqueue(otherView, key: key, authorization: secondReturn)
        #expect(pool.occupancy(owner: firstID).views == 1)
        #expect(pool.occupancy(owner: secondID).views == 1)

        // Return authorization (as held by a native text view) must not keep
        // the scene alive. Try a late detach before waiting for cleanup.
        first = nil
        try #require(retired == nil)
        let acceptedBeforeLateReturn = pool.returns
        pool.enqueue(PathClickTextView(), key: key, authorization: firstReturn)
        #expect(pool.returns == acceptedBeforeLateReturn)
        #expect(pool.occupancy(owner: firstID).views <= 1)

        // Permit a separately scheduled main-actor cleanup on deallocation.
        // This is a bounded test wait, not production timed eviction.
        let deadline = ContinuousClock.now + .seconds(4)
        while pool.occupancy(owner: firstID).views != 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(pool.occupancy(owner: firstID).views == 0)
        #expect(pool.occupancy(owner: firstID).profiles == 0)
        #expect(pool.occupancy(owner: firstID).orderedProfiles == 0)
        #expect(pool.occupancy(owner: secondID).views == 1)
        #expect(pool.occupancy.views == 1 && pool.occupancy.profiles == 1 && pool.occupancy.orderedProfiles == 1)

        // The live scene's layout remains usable through normal pool reuse.
        #expect(pool.dequeue(key: key, owner: secondID) === otherView)
        withExtendedLifetime(second) {}
    }

    @Test("Wrong-pool returns and retirement preserve live native hierarchy")
    func wrongPoolAndAttachedEntries() async throws {
        let pool = RenderedTextViewPool()
        let wrongPool = RenderedTextViewPool()
        var owner: PassiveTextPoolSceneLease? = pool.createSceneLease()
        let ownerID = try #require(owner?.ownerID)
        let authorization = try #require(owner?.returnAuthorization)
        let key = MarkdownAttributedStringBuilder.RenderKey(
            text: "synthetic", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
            isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark
        )
        let attached = PathClickTextView()
        wrongPool.enqueue(PathClickTextView(), key: key, authorization: authorization)
        #expect(wrongPool.occupancy.views == 0 && wrongPool.returns == 0)
        pool.enqueue(PathClickTextView(), key: key, authorization: authorization)
        pool.enqueue(attached, key: key, authorization: authorization)
        let host = NSView(frame: .zero)
        host.addSubview(attached)
        #expect(pool.occupancy(owner: ownerID).views == 2)

        owner = nil
        let deadline = ContinuousClock.now + .seconds(4)
        while pool.occupancy(owner: ownerID).views != 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(pool.occupancy(owner: ownerID).views == 1)
        #expect(attached.superview === host)
        // Even if someone still holds the retired UUID, dequeue cannot return
        // its stale authorized entry or disturb the native hierarchy.
        #expect(pool.dequeue(key: key, owner: ownerID) == nil)
        #expect(attached.superview === host)
        #expect(pool.occupancy.views == 0)
    }
}
