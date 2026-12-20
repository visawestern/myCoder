import Testing
import Foundation
@testable import myCoder

/// Каждый тест берёт свою сессию проверок (книга, п. 3.4): лимит слотов и
/// кэш не делятся с соседними suites, поэтому ожидание чужих слотов не нужно.
@MainActor
@Suite("MCPHealthSession — concurrency limiter + session cache")
struct MCPHealthSessionTests {

    @MainActor
    @Test func sessionCachesResults() {
        let s = MCPHealthSession()
        s.update("cache", .healthy)
        #expect(s.cachedStatus(for: "cache") == .healthy)
        #expect(s.cachedStatus(for: "cache-other") == nil)
    }

    @MainActor
    @Test func concurrencyLimitEnforced() {
        let s = MCPHealthSession()
        let begun = (0..<5).filter { s.beginCheck("conc-\($0)") }.count
        #expect(begun == 3)
    }

    @MainActor
    @Test func beginCheckDeduplicatesInFlight() {
        let s = MCPHealthSession()
        #expect(s.beginCheck("dup"))
        #expect(s.beginCheck("dup") == false) // already in-flight
    }

    @MainActor
    @Test func updateReleasesSlot() {
        let s = MCPHealthSession()
        for index in 0..<3 { #expect(s.beginCheck("rel-\(index)")) }
        #expect(s.beginCheck("rel-next") == false)
        s.update("rel-0", .healthy)
        #expect(s.cachedStatus(for: "rel-0") == .healthy)
        #expect(s.beginCheck("rel-next"))
    }

    @MainActor
    @Test func sessionsAreIndependent() {
        let first = MCPHealthSession()
        let second = MCPHealthSession()
        for index in 0..<3 { #expect(first.beginCheck("a-\(index)")) }
        first.update("shared-id", .unhealthy)
        #expect(second.beginCheck("b-0"))
        #expect(second.cachedStatus(for: "shared-id") == nil)
    }
}
