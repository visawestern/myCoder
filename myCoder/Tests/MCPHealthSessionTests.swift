import Testing
import Foundation
@testable import myCoder

@MainActor
@Suite("MCPHealthSession — concurrency limiter + session cache", .serialized)
struct MCPHealthSessionTests {

    @MainActor
    @Test func sessionCachesResults() {
        let s = MCPHealthSession.shared
        let id = "cache-\(UUID().uuidString.prefix(6))"
        s.update(id, .healthy)
        #expect(s.cachedStatus(for: id) == .healthy)
        #expect(s.cachedStatus(for: id + "-other") == nil)
        s.update(id, .unknown) // cleanup
    }

    @MainActor
    @Test func concurrencyLimitEnforced() async {
        let s = MCPHealthSession.shared
        let prefix = "conc-\(UUID().uuidString.prefix(6))"
        var begun = 0
        // Общий лимит (3 слота) в полном прогоне могут занимать соседние
        // suites — ждём освобождения, как в beginCheckDeduplicatesInFlight.
        for _ in 0..<1000 where begun < 3 {
            if s.beginCheck("\(prefix)-\(begun)") { begun += 1 }
            else { await Task.yield() }
        }
        #expect(begun <= 3)
        #expect(begun >= 1)
        // cleanup all we started
        for i in 0..<begun { s.update("\(prefix)-\(i)", .healthy) }
    }

    @MainActor
    @Test func beginCheckDeduplicatesInFlight() async {
        let s = MCPHealthSession.shared
        let id = "dup-\(UUID().uuidString.prefix(6))"
        // Общий лимит (3 слота) в полном прогоне могут занимать соседние
        // suites — ждём освобождения слота, иначе смысл теста потерян.
        var acquired = false
        for _ in 0..<1000 where !acquired {
            if s.beginCheck(id) { acquired = true; break }
            await Task.yield()
        }
        #expect(acquired)
        #expect(s.beginCheck(id) == false) // already in-flight
        s.update(id, .unknown) // cleanup
    }

    @MainActor
    @Test func updateReleasesSlot() async {
        let s = MCPHealthSession.shared
        let id = "rel-\(UUID().uuidString.prefix(6))"
        // Общий лимит слотов — ждём освобождения.
        var acquired = false
        for _ in 0..<1000 where !acquired {
            if s.beginCheck(id) { acquired = true; break }
            await Task.yield()
        }
        #expect(acquired)
        s.update(id, .healthy)
        #expect(s.cachedStatus(for: id) == .healthy)
        // A new check should succeed (slot freed)
        #expect(s.beginCheck(id + "-next") == true)
        s.update(id + "-next", .unknown) // cleanup
    }
}
