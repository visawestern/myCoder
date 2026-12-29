import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary request compaction preserves chronological complete groups")
struct OrdinaryContextCompactionPolicyTests {
    private typealias Policy = OrdinaryContextCompactionPolicy
    private let requestID = UUID()

    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    private func group(_ id: String, _ tokens: Int, _ state: Policy.Group.State = .completed) -> Policy.Group {
        .init(id: bytes(id), promptTokens: tokens, state: state)
    }

    private func request(prompt: Int = 800, capacity: Policy.Capacity = .providerAdvertised(tokens: 1_000),
                         reserve: Policy.OutputReserve = .encodedMaximum(tokens: 100),
                         usage: Policy.PromptUsage? = nil, groups: [Policy.Group],
                         ceiling: Int = 50, used: Int = 0,
                         trigger: Policy.Trigger = .preflight, cancelled: Bool = false) -> Policy.Request {
        .init(requestID: requestID, capacity: capacity, outputReserve: reserve,
              promptUsage: usage ?? .exactTokenization(requestID: requestID, tokens: prompt),
              groups: groups, summaryCeilingTokens: ceiling, compactionsUsed: used,
              trigger: trigger, isCancelled: cancelled)
    }

    @Test("Below the boundary nothing is removed; exactly 90 percent chooses the smallest full prefix")
    func thresholdAndMinimumPrefix() throws {
        let rows = [group("old-1", 100), group("old-2", 200), group("live-tools", 80, .protected)]
        #expect(Policy.decide(request(prompt: 799, groups: rows)) == .sendUnchanged(.belowThreshold))
        let atThreshold = Policy.decide(request(prompt: 800, groups: rows))
        guard case .compact(let plan) = atThreshold else {
            Issue.record("Expected threshold compaction")
            return
        }
        #expect(plan.compactPrefixIDs == [bytes("old-1")])
        #expect(plan.preserveSuffixIDs == [bytes("old-2"), bytes("live-tools")])
        #expect(plan.beforePromptTokens == 800)
        #expect(plan.projectedPromptTokens == 750)
        #expect(plan.nearThresholdTokens == 900)

        let larger = Policy.decide(request(prompt: 900, groups: rows))
        guard case .compact(let largerPlan) = larger else {
            Issue.record("Expected whole two-group prefix")
            return
        }
        #expect(largerPlan.compactPrefixIDs == [bytes("old-1"), bytes("old-2")])
        #expect(largerPlan.preserveSuffixIDs == [bytes("live-tools")])
        #expect(largerPlan.projectedPromptTokens == 650)
    }

    @Test("An interrupted group seals the complete remaining suffix, including later completed turns")
    func protectedMiddleAndLiveSuffix() {
        let sealed = [group("tiny-old", 40), group("interrupted", 500, .protected),
                      group("later-complete", 150), group("task-exchange", 80, .protected)]
        #expect(Policy.decide(request(prompt: 800, groups: sealed)) ==
                .sendUnchanged(.withinCapacityWithoutSafeCompaction))
        #expect(Policy.decide(request(prompt: 950, groups: sealed)) == .hold(.noSafeCompletedPrefix))
        let sufficient = [group("complete-old", 150), group("interrupted", 500, .protected),
                          group("later-complete", 100)]
        let decision = Policy.decide(request(groups: sufficient))
        guard case .compact(let plan) = decision else {
            Issue.record("Expected older complete group only")
            return
        }
        #expect(plan.compactPrefixIDs == [bytes("complete-old")])
        #expect(plan.preserveSuffixIDs == [bytes("interrupted"), bytes("later-complete")])
    }

    @Test("A matching positively typed provider overflow can compact below the local threshold once")
    func typedOverflowAndRetryBound() {
        let rows = [group("zero-net", 50), group("next-whole", 70), group("live", 40, .protected)]
        let rejected = Policy.Trigger.providerContextOverflow(requestID: requestID)
        let observed = Policy.PromptUsage.providerObserved(requestID: requestID, tokens: 700)
        let decision = Policy.decide(request(usage: observed, groups: rows, trigger: rejected))
        guard case .compact(let plan) = decision else {
            Issue.record("Expected one beneficial whole-prefix compaction")
            return
        }
        #expect(plan.trigger == rejected)
        #expect(plan.compactPrefixIDs == [bytes("zero-net"), bytes("next-whole")])
        #expect(plan.preserveSuffixIDs == [bytes("live")])
        #expect(Policy.decide(request(usage: observed, groups: rows, used: 1, trigger: rejected)) ==
                .hold(.retryExhausted))
        #expect(Policy.decide(request(groups: rows, trigger: .providerContextOverflow(requestID: UUID()))) ==
                .hold(.staleOverflow))
        #expect(Policy.decide(request(prompt: 800, groups: rows, used: 1)) ==
                .sendUnchanged(.withinCapacityAfterCompaction))
        #expect(Policy.decide(request(prompt: 950, groups: rows, used: 1)) == .hold(.retryExhausted))
    }

    @Test("Unknown capacity, reserve or current token accounting never invents a model limit")
    func unknownBudgetDoesNotGuess() {
        let rows = [group("old", 100)]
        let rejected = Policy.Trigger.providerContextOverflow(requestID: requestID)
        #expect(Policy.decide(request(capacity: .unknown, groups: rows)) == .sendUnchanged(.unknownBudget))
        #expect(Policy.decide(request(reserve: .unknown, groups: rows)) == .sendUnchanged(.unknownBudget))
        #expect(Policy.decide(request(usage: .unknown, groups: rows)) == .sendUnchanged(.unknownBudget))
        #expect(Policy.decide(request(usage: .providerObserved(requestID: UUID(), tokens: 950), groups: rows)) ==
                .sendUnchanged(.unknownBudget))
        #expect(Policy.decide(request(capacity: .unknown, groups: rows, trigger: rejected)) ==
                .hold(.unknownBudgetAfterOverflow))
        #expect(Policy.decide(request(usage: .unknown, groups: rows, used: 1, trigger: rejected)) ==
                .hold(.retryExhausted))
    }

    @Test("Coverage is additive, bytes are exact and overflow arithmetic fails safely")
    func exactIDsAndArithmetic() {
        let nfc = "\u{00e9}", nfd = "e\u{0301}"
        #expect(nfc == nfd)
        #expect(bytes(nfc) != bytes(nfd))
        let distinct = [group(nfc, 100), group(nfd, 100)]
        let decision = Policy.decide(request(groups: distinct))
        guard case .compact(let plan) = decision else {
            Issue.record("Canonically equivalent bytes are distinct group identities")
            return
        }
        #expect(plan.compactPrefixIDs == [bytes(nfc)])
        #expect(plan.preserveSuffixIDs == [bytes(nfd)])
        let duplicate = [group(nfc, 100), group(nfc, 100)]
        #expect(Policy.decide(request(groups: duplicate)) == .hold(.invalidAccounting))
        #expect(Policy.decide(request(groups: [group("", 100)])) == .hold(.invalidAccounting))
        #expect(Policy.decide(request(groups: [group("invalid", -1)])) == .hold(.invalidAccounting))
        #expect(Policy.decide(request(prompt: 10, groups: [group("impossible", 11)])) == .hold(.invalidAccounting))
        #expect(Policy.decide(request(groups: [group("huge", Int.max), group("overflow", 1)])) ==
                .hold(.invalidAccounting))
        #expect(Policy.decide(request(prompt: Int.max, capacity: .explicitUserOverride(tokens: Int.max),
                                      groups: [])) == .hold(.invalidAccounting))
        #expect(Policy.decide(request(capacity: .providerAdvertised(tokens: 0), groups: [])) ==
                .hold(.invalidAccounting))
        #expect(Policy.decide(request(reserve: .encodedMaximum(tokens: -1), groups: [])) ==
                .hold(.invalidAccounting))
        #expect(Policy.decide(request(groups: [], ceiling: 0)) == .hold(.invalidAccounting))
        // ceil(90% of 101) = 91, so 90 is strictly below the threshold.
        #expect(Policy.decide(request(prompt: 80, capacity: .explicitUserOverride(tokens: 101),
                                      reserve: .knownProviderDefault(tokens: 10), groups: [], ceiling: 5)) ==
                .sendUnchanged(.belowThreshold))
    }

    @Test("Cancellation wins over stale overflow, missing proof and exhausted retry")
    func cancelledBeforeAnything() {
        #expect(Policy.decide(request(capacity: .unknown, groups: [], used: 2,
                                      trigger: .providerContextOverflow(requestID: UUID()), cancelled: true)) ==
                .cancelled)
    }

    @Test("Prepared summary must be actually remeasured with exact retained order and only one attempt")
    func remeasurePreparedSummary() {
        let rows = [group("old", 100), group("next", 100), group("live", 50, .protected)]
        guard case .compact(let plan) = Policy.decide(request(groups: rows)) else {
            Issue.record("Expected source plan")
            return
        }
        let newID = UUID()
        func prepared(prompt: Int = 750, source: UUID? = nil, next: UUID? = nil,
                      reserve: Policy.OutputReserve? = nil, compacted: [Data]? = nil,
                      preserved: [Data]? = nil, usage: Policy.PromptUsage? = nil,
                      used: Int = 1, cancelled: Bool = false) -> Policy.PreparedCompaction {
            .init(sourceRequestID: source ?? plan.sourceRequestID, newRequestID: next ?? newID,
                  capacity: plan.capacity, outputReserve: reserve ?? plan.outputReserve,
                  compactedPrefixIDs: compacted ?? plan.compactPrefixIDs,
                  preservedSuffixIDs: preserved ?? plan.preserveSuffixIDs,
                  promptUsage: usage ?? .exactTokenization(requestID: newID, tokens: prompt),
                  compactionsUsed: used, isCancelled: cancelled)
        }
        #expect(Policy.validatePrepared(prepared(), against: plan) == .fits)
        #expect(Policy.validatePrepared(prepared(prompt: 800), against: plan) == .hold(.compactedPayloadStillTooLarge))
        #expect(Policy.validatePrepared(prepared(used: 2), against: plan) == .hold(.retryExhausted))
        #expect(Policy.validatePrepared(prepared(used: 0), against: plan) == .hold(.retryExhausted))
        #expect(Policy.validatePrepared(prepared(source: UUID()), against: plan) == .hold(.mismatchedCompactionReceipt))
        #expect(Policy.validatePrepared(prepared(next: plan.sourceRequestID), against: plan) ==
                .hold(.mismatchedCompactionReceipt))
        #expect(Policy.validatePrepared(prepared(reserve: .encodedMaximum(tokens: 101)), against: plan) ==
                .hold(.mismatchedCompactionReceipt))
        #expect(Policy.validatePrepared(prepared(compacted: []), against: plan) == .hold(.mismatchedCompactionReceipt))
        #expect(Policy.validatePrepared(prepared(preserved: Array(plan.preserveSuffixIDs.reversed())), against: plan) ==
                .hold(.mismatchedCompactionReceipt))
        #expect(Policy.validatePrepared(prepared(usage: .providerObserved(requestID: newID, tokens: 750)), against: plan) ==
                .hold(.unverifiedCompactedUsage))
        #expect(Policy.validatePrepared(prepared(usage: .exactTokenization(requestID: UUID(), tokens: 750)), against: plan) ==
                .hold(.unverifiedCompactedUsage))
        #expect(Policy.validatePrepared(prepared(cancelled: true), against: plan) == .cancelled)
    }
}
