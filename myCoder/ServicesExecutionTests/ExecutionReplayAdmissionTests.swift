import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServicesExecution

@Suite("Physical local-list evidence at execution admission")
struct ExecutionReplayAdmissionTests {
    typealias Cache = ToolCallRepeatCache
    private let quoted = WebToolCall(name: "list_dir", arguments: ["path": "'/missing'"])

    @Test func distinctReceiptsRequiredForRepeatBlockAndExplicitRetry() throws {
        var cache = Cache()
        let owner = UUID()
        let revision = UUID()
        cache.bind(ownerID: owner)
        func admit() -> Cache.Admission {
            cache.admit(quoted, ownerID: owner, accessLevel: .askBeforeChanges,
                        localFailureEligible: true, backgroundRevision: revision)
        }
        func record(_ ticket: Cache.ExecutionTicket) {
            cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: .askBeforeChanges,
                           backgroundRevision: revision)
        }
        guard case .execute(let first?) = admit() else {
            Issue.record("First listing rejected")
            return
        }
        record(first)
        record(first)
        cache.bind(ownerID: owner)
        cache.invalidate(ownerID: UUID())
        guard case .execute(let second?) = admit() else {
            Issue.record("Duplicate receipt was counted twice")
            return
        }
        record(second)
        cache.allowExplicitRetry(quoted, ownerID: UUID())
        guard case .repeatBlocked(let reason) = admit() else {
            Issue.record("Unbounded failing list")
            return
        }
        #expect(reason.contains("not executed"))
        cache.allowExplicitRetry(quoted, ownerID: owner)
        guard case .execute(let third?) = admit() else {
            Issue.record("Explicit retry blocked")
            return
        }
        cache.invalidate(ownerID: owner)
        record(third)
        guard case .execute(let fourth?) = admit() else {
            Issue.record("Invalidation did not reset evidence")
            return
        }
        record(fourth)
        guard case .execute(.some) = admit() else {
            Issue.record("Retired receipt reused")
            return
        }
    }

    @Test func replayAuthorityChecksAndBoundedPendingReceipts() {
        var cache = Cache()
        let owner = UUID()
        let revision = UUID()
        func admit(_ call: WebToolCall) -> Cache.Admission {
            cache.admit(call, ownerID: owner, accessLevel: .askBeforeChanges,
                        localFailureEligible: true, backgroundRevision: revision)
        }
        guard case .stale = admit(quoted) else {
            Issue.record("Unbound owner accepted")
            return
        }
        cache.bind(ownerID: owner)
        for path in ["", "/tmp", "'relative'", "'/tmp\""] {
            let other = WebToolCall(name: "list_dir", arguments: ["path": path])
            guard case .execute(nil) = admit(other) else {
                Issue.record("Unexpected ticket for \(path)")
                return
            }
        }
        for _ in 0..<128 {
            guard case .execute(.some) = admit(quoted) else {
                Issue.record("Ticket budget lost")
                return
            }
        }
        guard case .execute(nil) = admit(quoted) else {
            Issue.record("Unbounded pending queue")
            return
        }
        guard case .execute(let ticket?) = admit(quoted) else {
            Issue.record("Did not recover after overflow")
            return
        }
        cache.complete(ticket, evidence: .missingQuotedListPath, accessLevel: .fullAccess, backgroundRevision: revision)
        guard case .execute(let current?) = admit(quoted) else {
            Issue.record("Access rotation stuck")
            return
        }
        cache.complete(current, evidence: .missingQuotedListPath, accessLevel: .askBeforeChanges, backgroundRevision: UUID())
        guard case .execute(let last?) = admit(quoted) else {
            Issue.record("Mismatched revision counted")
            return
        }
        cache.complete(last, evidence: .missingQuotedListPath, accessLevel: .askBeforeChanges, backgroundRevision: revision)
        guard case .execute(.some) = admit(quoted) else {
            Issue.record("Obsolete failures leaked")
            return
        }
    }
}
