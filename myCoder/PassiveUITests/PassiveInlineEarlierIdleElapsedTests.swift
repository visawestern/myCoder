import Foundation
import Testing
@testable import MyCoderUI

/// Deterministic clock bookkeeping only, not proof of actual native visibility.
@Suite("Inline earlier history elapsed encounter accounting")
struct PassiveInlineEarlierIdleElapsedTests {
    @MainActor
    @Test("The entire earlier inline page must fit the native marker observation budget")
    func observationBudgetBoundary() {
        #expect(PassiveInlineEarlierCacheRuntime.maximumObservedInlineRows == 512)
        #expect(!PassiveInlineEarlierCacheRuntime.admitsObservationRowCount(0))
        #expect(PassiveInlineEarlierCacheRuntime.admitsObservationRowCount(1))
        #expect(PassiveInlineEarlierCacheRuntime.admitsObservationRowCount(512))
        #expect(!PassiveInlineEarlierCacheRuntime.admitsObservationRowCount(513))
        #expect(!PassiveInlineEarlierCacheRuntime.admitsObservationRowCount(Int.max))
    }

    @Test("Every complete earlier group must have been genuinely encountered")
    func unseenGroupHasNoDeadline() throws {
        let a = Data("synthetic-a".utf8), b = Data("synthetic-b".utf8)
        let now = ContinuousClock.now
        var state = PassiveInlineEarlierIdleElapsed()
        state.record([a], eligible: [a, b], now: now)
        #expect(state.due(for: [a, b]) == nil)
        state.record([b], eligible: [a, b], now: now + .seconds(2))
        let due = try #require(state.due(for: [a, b]))
        #expect(due == now + .seconds(302))
        #expect(now + .milliseconds(301_999) < due)
        #expect(now + .seconds(302) == due)
    }

    @Test("A later actual re-view renews the whole-group deadline; stale observations never shorten it")
    func laterReviewExtendsDeadline() {
        let a = Data("synthetic-a".utf8), b = Data("synthetic-b".utf8)
        let now = ContinuousClock.now
        var state = PassiveInlineEarlierIdleElapsed()
        state.record([a, b], eligible: [a, b], now: now)
        #expect(state.due(for: [a, b]) == now + .seconds(300))
        state.record([a], eligible: [a, b], now: now + .seconds(299))
        state.record([a], eligible: [a, b], now: now + .seconds(1))
        #expect(state.due(for: [a, b]) == now + .seconds(599))
    }

    @Test("Groups removed from this exact earlier prefix cannot authorize a replacement")
    func removedAndForeignGroupsHaveNoAuthority() {
        let a = Data("synthetic-a".utf8), b = Data("synthetic-b".utf8)
        let now = ContinuousClock.now
        var state = PassiveInlineEarlierIdleElapsed()
        state.record([a], eligible: [a], now: now)
        state.record([b], eligible: [a], now: now + .seconds(5))
        #expect(state.due(for: [b]) == nil)
        state.record([], eligible: [b], now: now + .seconds(6))
        #expect(state.due(for: [a]) == nil)
        #expect(state.due(for: []) == nil)
    }
}
