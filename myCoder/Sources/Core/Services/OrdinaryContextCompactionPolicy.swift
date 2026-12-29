import Foundation

/// Pure planning for a single ordinary (full chronological history) request.
/// Never reads history, creates a summary, trims a message, or dispatches.
/// The host must bind each receipt to the exact current owner and wire payload.
package enum OrdinaryContextCompactionPolicy {
    package enum Capacity: Equatable, Sendable {
        case providerAdvertised(tokens: Int)
        case explicitUserOverride(tokens: Int)
        case unknown

        var tokens: Int? {
            switch self {
            case .providerAdvertised(let tokens), .explicitUserOverride(let tokens): return tokens
            case .unknown: return nil
            }
        }
    }

    package enum OutputReserve: Equatable, Sendable {
        case encodedMaximum(tokens: Int)
        case knownProviderDefault(tokens: Int)
        case unknown

        var tokens: Int? {
            switch self {
            case .encodedMaximum(let tokens), .knownProviderDefault(let tokens): return tokens
            case .unknown: return nil
            }
        }
    }

    /// Current payload token accounting, never a prior turn's usage estimate.
    package enum PromptUsage: Equatable, Sendable {
        case exactTokenization(requestID: UUID, tokens: Int)
        case providerObserved(requestID: UUID, tokens: Int)
        case unknown

        /// - Input: the request owning this exact token accounting.
        /// - Output: its known count only on an exact receipt match.
        /// - What: a stale provider usage count cannot cause compaction.
        /// - Dependencies: UUID equality.
        func tokens(for requestID: UUID) -> Int? {
            switch self {
            case let .exactTokenization(owner, tokens), let .providerObserved(owner, tokens):
                return owner == requestID ? tokens : nil
            case .unknown: return nil
            }
        }
    }

    package enum Trigger: Equatable, Sendable {
        case preflight
        /// Only a positively classified provider context-window rejection.
        /// Ordinary transport failures and output-length finishes are not this case.
        case providerContextOverflow(requestID: UUID)
    }

    /// One chronological, indivisible group: a user turn and its accepted
    /// model/tool events. Incomplete/interrupted/outstanding groups are protected.
    /// IDs are exact bytes, not Swift's canonical-equivalent String identity.
    package struct Group: Equatable, Sendable {
        package enum State: Equatable, Sendable {
            case completed
            case protected
        }

        package let id: Data
        package let promptTokens: Int
        package let state: State

        package init(id: Data, promptTokens: Int, state: State) {
            self.id = id
            self.promptTokens = promptTokens
            self.state = state
        }
    }

    package struct Request: Equatable, Sendable {
        package let requestID: UUID
        package let capacity: Capacity
        package let outputReserve: OutputReserve
        package let promptUsage: PromptUsage
        /// Exactly ordered complete accounting ledger for this request.
        /// Group costs exclude fixed system/tools/current request overhead.
        package let groups: [Group]
        /// Maximum accounted replacement summary tokens, including its
        /// message/template framing. The real payload must be measured again.
        package let summaryCeilingTokens: Int
        package let compactionsUsed: Int
        package let trigger: Trigger
        package let isCancelled: Bool

        package init(requestID: UUID, capacity: Capacity, outputReserve: OutputReserve,
                     promptUsage: PromptUsage, groups: [Group], summaryCeilingTokens: Int,
                     compactionsUsed: Int, trigger: Trigger = .preflight, isCancelled: Bool = false) {
            self.requestID = requestID
            self.capacity = capacity
            self.outputReserve = outputReserve
            self.promptUsage = promptUsage
            self.groups = groups
            self.summaryCeilingTokens = summaryCeilingTokens
            self.compactionsUsed = compactionsUsed
            self.trigger = trigger
            self.isCancelled = isCancelled
        }
    }

    package struct Plan: Equatable, Sendable {
        package let sourceRequestID: UUID
        package let capacity: Capacity
        package let outputReserve: OutputReserve
        package let compactPrefixIDs: [Data]
        package let preserveSuffixIDs: [Data]
        package let beforePromptTokens: Int
        /// Planning accounting only; never proof that a generated summary fits.
        package let projectedPromptTokens: Int
        package let nearThresholdTokens: Int
        package let trigger: Trigger
    }

    package enum ProceedReason: Equatable, Sendable {
        case belowThreshold
        case unknownBudget
        case withinCapacityWithoutSafeCompaction
        case withinCapacityAfterCompaction
    }

    package enum HoldReason: Equatable, Sendable {
        case invalidAccounting
        case staleOverflow
        case unknownBudgetAfterOverflow
        case noSafeCompletedPrefix
        case retryExhausted
        case mismatchedCompactionReceipt
        case unverifiedCompactedUsage
        case compactedPayloadStillTooLarge
    }

    package enum Decision: Equatable, Sendable {
        case cancelled
        /// Keep every original model-bound message. Does not claim fit
        /// for unknown budget and does not authorize a transport.
        case sendUnchanged(ProceedReason)
        case compact(Plan)
        /// No summary/retry or silent deletion is permitted by this policy.
        case hold(HoldReason)
    }

    /// - Input: exact request accounting, chronology, trigger and local retry count.
    /// - Output: preserve unchanged, smallest safe whole-prefix plan, hold, or cancellation.
    /// - What: compact only at ceil(90% of known window) or confirmed matching overflow.
    /// - Dependencies: exact current receipt and additive group cost accounting.
    package static func decide(_ request: Request) -> Decision {
        guard !request.isCancelled else { return .cancelled }
        let rejected: Bool
        switch request.trigger {
        case .preflight:
            rejected = false
        case .providerContextOverflow(let owner):
            guard owner == request.requestID else { return .hold(.staleOverflow) }
            rejected = true
        }
        guard request.compactionsUsed >= 0, request.summaryCeilingTokens > 0,
              let totalGroupTokens = groupTokenTotal(request.groups) else {
            return .hold(.invalidAccounting)
        }
        if let limit = request.capacity.tokens, limit <= 0 { return .hold(.invalidAccounting) }
        if let reserve = request.outputReserve.tokens, reserve <= 0 { return .hold(.invalidAccounting) }
        guard let capacity = request.capacity.tokens, let reserve = request.outputReserve.tokens,
              let prompt = request.promptUsage.tokens(for: request.requestID) else {
            if rejected {
                return .hold(request.compactionsUsed > 0 ? .retryExhausted : .unknownBudgetAfterOverflow)
            }
            return .sendUnchanged(.unknownBudget)
        }
        guard prompt >= 0, totalGroupTokens <= prompt,
              let total = checkedSum(prompt, reserve) else { return .hold(.invalidAccounting) }
        // ceil(0.9 * capacity), without floating-point or multiplication overflow.
        let threshold = capacity - capacity / 10
        if !rejected, total < threshold { return .sendUnchanged(.belowThreshold) }
        if request.compactionsUsed > 0 {
            if !rejected, total <= capacity { return .sendUnchanged(.withinCapacityAfterCompaction) }
            return .hold(.retryExhausted)
        }

        var removed = 0
        for (index, group) in request.groups.enumerated() {
            // A protected group in the middle seals the whole remaining
            // suffix. Do not jump past it, reorder or split any exchange.
            guard group.state == .completed else { break }
            removed += group.promptTokens
            guard removed > request.summaryCeilingTokens else { continue }
            // Strictly positive net saving also guarantees no summation overflow.
            let projectedPrompt = prompt - removed + request.summaryCeilingTokens
            let projectedTotal = projectedPrompt + reserve
            guard projectedTotal < threshold else { continue }
            return .compact(Plan(
                sourceRequestID: request.requestID, capacity: request.capacity,
                outputReserve: request.outputReserve,
                compactPrefixIDs: request.groups.prefix(index + 1).map(\.id),
                preserveSuffixIDs: request.groups.dropFirst(index + 1).map(\.id),
                beforePromptTokens: prompt, projectedPromptTokens: projectedPrompt,
                nearThresholdTokens: threshold, trigger: request.trigger
            ))
        }
        if !rejected, total <= capacity {
            return .sendUnchanged(.withinCapacityWithoutSafeCompaction)
        }
        return .hold(.noSafeCompletedPrefix)
    }

    /// A new encoded payload after one proposed compaction. The caller must
    /// authenticate both owner and exact source interval/retained bytes; IDs
    /// alone are not authority and cannot prove that a summary is correct.
    package struct PreparedCompaction: Equatable, Sendable {
        package let sourceRequestID: UUID
        package let newRequestID: UUID
        package let capacity: Capacity
        package let outputReserve: OutputReserve
        package let compactedPrefixIDs: [Data]
        package let preservedSuffixIDs: [Data]
        package let promptUsage: PromptUsage
        package let compactionsUsed: Int
        package let isCancelled: Bool

        package init(sourceRequestID: UUID, newRequestID: UUID, capacity: Capacity,
                     outputReserve: OutputReserve, compactedPrefixIDs: [Data],
                     preservedSuffixIDs: [Data], promptUsage: PromptUsage,
                     compactionsUsed: Int, isCancelled: Bool = false) {
            self.sourceRequestID = sourceRequestID
            self.newRequestID = newRequestID
            self.capacity = capacity
            self.outputReserve = outputReserve
            self.compactedPrefixIDs = compactedPrefixIDs
            self.preservedSuffixIDs = preservedSuffixIDs
            self.promptUsage = promptUsage
            self.compactionsUsed = compactionsUsed
            self.isCancelled = isCancelled
        }
    }

    package enum PreparedDecision: Equatable, Sendable {
        case cancelled
        case fits
        case hold(HoldReason)
    }

    /// - Input: the exact plan and a new payload with fresh full tokenization.
    /// - Output: measured budget fit (not permission), cancellation, or hold.
    /// - What: require exactly one compaction, same capacity/reserve and identical ordered IDs.
    /// - Dependencies: host-authenticated source interval/suffix and current payload tokenization.
    package static func validatePrepared(_ prepared: PreparedCompaction, against plan: Plan) -> PreparedDecision {
        guard !prepared.isCancelled else { return .cancelled }
        guard prepared.compactionsUsed == 1 else { return .hold(.retryExhausted) }
        guard prepared.sourceRequestID == plan.sourceRequestID,
              prepared.newRequestID != plan.sourceRequestID,
              prepared.capacity == plan.capacity, prepared.outputReserve == plan.outputReserve,
              prepared.compactedPrefixIDs == plan.compactPrefixIDs,
              prepared.preservedSuffixIDs == plan.preserveSuffixIDs else {
            return .hold(.mismatchedCompactionReceipt)
        }
        // A future retry has not been sent yet; only exact current
        // tokenization, never copied usage from a previous POST, can prove fit.
        guard case let .exactTokenization(owner, prompt) = prepared.promptUsage,
              owner == prepared.newRequestID, prompt >= 0,
              let reserve = prepared.outputReserve.tokens,
              let total = checkedSum(prompt, reserve) else { return .hold(.unverifiedCompactedUsage) }
        guard prompt < plan.beforePromptTokens, total < plan.nearThresholdTokens else {
            return .hold(.compactedPayloadStillTooLarge)
        }
        return .fits
    }

    /// - Input: the exact chronological group descriptors.
    /// - Output: their sum, or nil for duplicate/empty IDs or invalid costs.
    /// - What: validate accounting once without moving any row or group.
    /// - Dependencies: checkedSum and exact Data equality.
    private static func groupTokenTotal(_ groups: [Group]) -> Int? {
        var seen = Set<Data>()
        var total = 0
        for group in groups {
            guard !group.id.isEmpty, seen.insert(group.id).inserted, group.promptTokens >= 0,
                  let next = checkedSum(total, group.promptTokens) else { return nil }
            total = next
        }
        return total
    }

    /// - Input: two nonnegative, known token counts.
    /// - Output: sum or nil when representable arithmetic is impossible.
    /// - What: fail safely on overflow without discarding request content.
    /// - Dependencies: Int checked arithmetic.
    private static func checkedSum(_ lhs: Int, _ rhs: Int) -> Int? {
        guard lhs >= 0, rhs >= 0 else { return nil }
        let (sum, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? nil : sum
    }
}
