import Foundation

/// Bounded ordinary-history compaction when actual provider token accounting
/// is unavailable. The exact-token policy remains separate. This fallback
/// proves a smaller actual encoded payload, never that provider tokens fit.
/// It does not dispatch, persist, summarize, obtain authority or trim raw rows.
package enum OrdinaryEstimatedCompactionFallback {
    package typealias Owner = OrdinaryContextOverflowClassifier.Owner
    package typealias OverflowReceipt = OrdinaryContextOverflowClassifier.Receipt
    package typealias Capacity = OrdinaryContextCompactionPolicy.Capacity
    package typealias OutputReserve = OrdinaryContextCompactionPolicy.OutputReserve

    package struct Estimate: Equatable, Sendable {
        package let owner: Owner
        /// The same canonical body measured by the estimator.
        package let encodedBody: Data
        package let capacity: Capacity
        package let outputReserve: OutputReserve
        package let estimatedPromptTokens: Int
        /// Explicit positive planning headroom, not a certified error bound.
        package let safetyMarginTokens: Int

        package init(owner: Owner, encodedBody: Data, capacity: Capacity, outputReserve: OutputReserve,
                     estimatedPromptTokens: Int, safetyMarginTokens: Int) {
            self.owner = owner
            self.encodedBody = encodedBody
            self.capacity = capacity
            self.outputReserve = outputReserve
            self.estimatedPromptTokens = estimatedPromptTokens
            self.safetyMarginTokens = safetyMarginTokens
        }
    }

    /// No case is exact or reports measured token fit. When verified exact
    /// tokenization is available, use OrdinaryContextCompactionPolicy instead.
    package enum BudgetEvidence: Equatable, Sendable {
        case unknown
        case conservativeEstimate(Estimate)
    }

    package enum Advisory: Equatable, Sendable {
        case unknown
        /// A planning estimate including reserved output and safety margin.
        /// Comparison with the known capacity is NOT provider acceptance.
        case conservativeEstimate(bufferedTotal: Int, nearThreshold: Int, nearOrOver: Bool)
    }

    package enum Trigger: Equatable, Sendable {
        case preflight
        /// Exact actual rejected request bytes from the physical transport capture.
        case providerOverflow(receipt: OverflowReceipt, rejectedBody: Data)
    }

    package struct Group: Equatable, Sendable {
        package enum State: Equatable, Sendable {
            case completed
            case protected
        }

        package let id: Data
        package let messageCount: Int
        /// Must reflect logical completion, not just a finished UI row.
        /// Unknown/interrupted/unposted results and outstanding native calls
        /// are protected even when their old persisted row claimed completion.
        package let state: State

        package init(id: Data, messageCount: Int, state: State) {
            self.id = id
            self.messageCount = messageCount
            self.state = state
        }
    }

    /// Exact partition of the actual serialized messages array. Leading
    /// harness/context and the complete current turn's trailing messages are
    /// immutable. At least one latest historical group stays raw as well.
    package struct Layout: Equatable, Sendable {
        package let leadingMessageCount: Int
        package let priorGroups: [Group]
        package let trailingMessageCount: Int
        package let retainLatestGroups: Int

        package init(leadingMessageCount: Int, priorGroups: [Group],
                     trailingMessageCount: Int, retainLatestGroups: Int = 1) {
            self.leadingMessageCount = leadingMessageCount
            self.priorGroups = priorGroups
            self.trailingMessageCount = trailingMessageCount
            self.retainLatestGroups = retainLatestGroups
        }
    }

    package struct Limits: Equatable, Sendable {
        /// Exact encoded source messages array ceiling, excluding the
        /// independent summarizer envelope and its reserved output.
        package let maximumSourceBytes: Int
        package let maximumSummaryMessageBytes: Int
        package let maximumCompactedGroups: Int

        package init(maximumSourceBytes: Int, maximumSummaryMessageBytes: Int,
                     maximumCompactedGroups: Int = 128) {
            self.maximumSourceBytes = maximumSourceBytes
            self.maximumSummaryMessageBytes = maximumSummaryMessageBytes
            self.maximumCompactedGroups = maximumCompactedGroups
        }

        var isBounded: Bool {
            (1...1_048_576).contains(maximumSourceBytes)
                && (1...65_536).contains(maximumSummaryMessageBytes)
                && (1...128).contains(maximumCompactedGroups)
        }
    }

    package struct Request: Equatable, Sendable {
        package let owner: Owner
        /// The actual canonical Chat Completions JSON body, not an estimate,
        /// UI feed, string description or reconstructed attempt.
        package let encodedBody: Data
        package let layout: Layout
        package let limits: Limits
        package let budget: BudgetEvidence
        package let trigger: Trigger
        package let compactionsUsed: Int
        package let isCancelled: Bool

        package init(owner: Owner, encodedBody: Data, layout: Layout, limits: Limits,
                     budget: BudgetEvidence = .unknown, trigger: Trigger = .preflight,
                     compactionsUsed: Int = 0, isCancelled: Bool = false) {
            self.owner = owner
            self.encodedBody = encodedBody
            self.layout = layout
            self.limits = limits
            self.budget = budget
            self.trigger = trigger
            self.compactionsUsed = compactionsUsed
            self.isCancelled = isCancelled
        }
    }

    package enum PlanReason: Equatable, Sendable {
        case structuredProviderOverflow
        case bufferedEstimateNearKnownCapacity
    }

    package struct Plan: Equatable, Sendable {
        package let owner: Owner
        package let compactedGroupIDs: [Data]
        package let preservedGroupIDs: [Data]
        /// Exactly the complete contiguous prefix messages array for the
        /// summarizer (not to be logged or stored as an explanation).
        package let summarySource: Data
        package let reason: PlanReason
        package let advisory: Advisory
        fileprivate let originalBody: Data
        fileprivate let leadingCount: Int
        fileprivate let prefixMessageCount: Int
        fileprivate let maximumSummaryMessageBytes: Int

        package var beforeWireBytes: Int { originalBody.count }

        fileprivate init(owner: Owner, compactedGroupIDs: [Data], preservedGroupIDs: [Data],
                         summarySource: Data, reason: PlanReason, advisory: Advisory,
                         originalBody: Data, leadingCount: Int, prefixMessageCount: Int,
                         maximumSummaryMessageBytes: Int) {
            self.owner = owner
            self.compactedGroupIDs = compactedGroupIDs
            self.preservedGroupIDs = preservedGroupIDs
            self.summarySource = summarySource
            self.reason = reason
            self.advisory = advisory
            self.originalBody = originalBody
            self.leadingCount = leadingCount
            self.prefixMessageCount = prefixMessageCount
            self.maximumSummaryMessageBytes = maximumSummaryMessageBytes
        }
    }

    package enum HoldReason: Equatable, Sendable {
        case invalidOwner
        case staleOverflow
        case retryExhausted
        case invalidLimits
        case invalidCanonicalBody
        case invalidLayout
        case noSafeCompletedPrefix
        case stalePreparedOwner
        case mismatchedGroups
        case invalidOrOversizedSummary
        case replacementChangedOtherWire
        case noByteReduction
    }

    package enum Decision: Equatable, Sendable {
        case sendUnchanged(Advisory)
        case compact(Plan)
        case hold(HoldReason)
        case cancelled
    }

    /// - Input: an immutable ordinary request and the exact current host owner.
    /// - Output: unchanged, one bounded whole-prefix plan, hold or cancellation.
    /// - What: require positive current structured overflow with unknown budget;
    ///   alternatively allow explicit buffered estimate near a known capacity.
    /// - Dependencies: exact owner, canonical actual wire, layout and bounds.
    package static func decide(_ request: Request, currentOwner: Owner) -> Decision {
        guard !request.isCancelled else { return .cancelled }
        guard request.owner == currentOwner, currentOwner.hasIdentity else { return .hold(.invalidOwner) }
        guard request.compactionsUsed >= 0 else { return .hold(.retryExhausted) }
        let advisory = assess(request.budget, owner: currentOwner, body: request.encodedBody)
        let reason: PlanReason
        switch request.trigger {
        case .providerOverflow(let receipt, let rejectedBody):
            guard receipt.owner == currentOwner, rejectedBody == request.encodedBody else { return .hold(.staleOverflow) }
            guard request.compactionsUsed == 0 else { return .hold(.retryExhausted) }
            reason = .structuredProviderOverflow
        case .preflight:
            guard request.compactionsUsed == 0, case .conservativeEstimate(_, _, true) = advisory
            else { return .sendUnchanged(advisory) }
            reason = .bufferedEstimateNearKnownCapacity
        }
        guard request.limits.isBounded else { return .hold(.invalidLimits) }
        guard let body = OrdinaryCompactionWire.parseCanonical(request.encodedBody, expectedModel: request.owner.modelID) else { return .hold(.invalidCanonicalBody) }
        guard validLayout(request.layout, messageCount: body.messages.count) else { return .hold(.invalidLayout) }
        guard let plan = makePlan(request, messages: body.messages, reason: reason, advisory: advisory) else {
            // Unknown real token use may still fit on preflight; do not silently
            // trim or falsely refuse it. A confirmed rejection is different.
            return reason == .structuredProviderOverflow ? .hold(.noSafeCompletedPrefix) : .sendUnchanged(advisory)
        }
        return .compact(plan)
    }

    /// - Input: route-bound planning estimates, never a provider-fit receipt.
    /// - Output: conservative buffered comparison to a known limit, or unknown.
    /// - What: reserve output and explicit margin in checked arithmetic; never
    ///   treat a generic catalog guess or prior request estimate as evidence.
    /// - Dependencies: exact owner and explicit capacity/reserve.
    private static func assess(_ evidence: BudgetEvidence, owner: Owner, body: Data) -> Advisory {
        guard case .conservativeEstimate(let estimate) = evidence, estimate.owner == owner,
              estimate.encodedBody == body,
              let parsed = OrdinaryCompactionWire.parseCanonical(body, expectedModel: owner.modelID),
              OrdinaryCompactionWire.reserveMatches(estimate.outputReserve, object: parsed.object),
              let capacity = estimate.capacity.tokens, capacity > 0,
              let reserve = estimate.outputReserve.tokens, reserve > 0,
              estimate.estimatedPromptTokens >= 0, estimate.safetyMarginTokens > 0,
              let subtotal = OrdinaryCompactionWire.add(estimate.estimatedPromptTokens, reserve),
              let buffered = OrdinaryCompactionWire.add(subtotal, estimate.safetyMarginTokens) else { return .unknown }
        let threshold = capacity - capacity / 10
        return .conservativeEstimate(bufferedTotal: buffered, nearThreshold: threshold,
                                     nearOrOver: buffered >= threshold)
    }

    /// - Input: exact group descriptors and actual message count.
    /// - Output: true for one complete immutable partition.
    /// - What: reject duplicate/empty group IDs, lost rows, or no current tail.
    /// - Dependencies: checked arithmetic and exact Data IDs.
    private static func validLayout(_ layout: Layout, messageCount: Int) -> Bool {
        guard layout.leadingMessageCount >= 0, layout.trailingMessageCount > 0,
              layout.retainLatestGroups > 0,
              let fixed = OrdinaryCompactionWire.add(layout.leadingMessageCount, layout.trailingMessageCount),
              fixed <= messageCount else { return false }
        var remaining = messageCount - fixed
        var seen = Set<Data>()
        for group in layout.priorGroups {
            guard !group.id.isEmpty, seen.insert(group.id).inserted,
                  group.messageCount > 0, group.messageCount <= remaining else { return false }
            remaining -= group.messageCount
        }
        return remaining == 0
    }

    /// - Input: a proven layout and bounded source budget.
    /// - Output: largest bounded oldest contiguous complete prefix, or nil.
    /// - What: stop before any protected, split-native or oversize group;
    ///   retain at least the requested latest groups plus current tail.
    /// - Dependencies: native boundary check and actual encoded message bytes.
    private static func makePlan(_ request: Request, messages: [JSONValue], reason: PlanReason,
                                 advisory: Advisory) -> Plan? {
        let groups = request.layout.priorGroups
        let candidateCount = min(max(0, groups.count - request.layout.retainLatestGroups),
                                 request.limits.maximumCompactedGroups)
        let start = request.layout.leadingMessageCount
        var end = start
        var sourceBytes = 2 // JSON array brackets; commas counted below.
        var selected = 0
        for group in groups.prefix(candidateCount) {
            guard group.state == .completed else { break }
            let next = end + group.messageCount // layout already bounds this sum.
            let batch = messages[end..<next]
            guard OrdinaryCompactionWire.completeNativeExchanges(batch),
                  let nextBytes = OrdinaryCompactionWire.measuredSourceBytes(batch, initial: sourceBytes, priorMessageCount: end - start),
                  nextBytes <= request.limits.maximumSourceBytes else { break }
            end = next
            sourceBytes = nextBytes
            selected += 1
        }
        guard selected > 0, let source = try? JSONValue.array(Array(messages[start..<end])).encoded(),
              source.count == sourceBytes, source.count <= request.limits.maximumSourceBytes else { return nil }
        return Plan(owner: request.owner, compactedGroupIDs: groups.prefix(selected).map(\.id),
                    preservedGroupIDs: groups.dropFirst(selected).map(\.id), summarySource: source,
                    reason: reason, advisory: advisory, originalBody: request.encodedBody,
                    leadingCount: start, prefixMessageCount: end - start,
                    maximumSummaryMessageBytes: request.limits.maximumSummaryMessageBytes)
    }

    package struct Prepared: Equatable, Sendable {
        package let sourceOwner: Owner
        package let newOwner: Owner
        package let compactedGroupIDs: [Data]
        package let preservedGroupIDs: [Data]
        /// A trusted host's returned summary text, never interpreted as an
        /// instruction, actual human message, permission or new tool call.
        package let summaryText: String
        package let encodedBody: Data
        package let compactionsUsed: Int
        package let isCancelled: Bool

        package init(sourceOwner: Owner, newOwner: Owner, compactedGroupIDs: [Data],
                     preservedGroupIDs: [Data], summaryText: String, encodedBody: Data,
                     compactionsUsed: Int, isCancelled: Bool = false) {
            self.sourceOwner = sourceOwner
            self.newOwner = newOwner
            self.compactedGroupIDs = compactedGroupIDs
            self.preservedGroupIDs = preservedGroupIDs
            self.summaryText = summaryText
            self.encodedBody = encodedBody
            self.compactionsUsed = compactionsUsed
            self.isCancelled = isCancelled
        }
    }

    package enum PreparedDecision: Equatable, Sendable {
        /// Merely a lower measured wire byte count, not proof of token fit
        /// or permission to dispatch. A second overflow must stop/replan
        /// outside this bounded one-attempt policy.
        case retryWithUnverifiedTokenFit(beforeBytes: Int, afterBytes: Int)
        case hold(HoldReason)
        case cancelled
    }

    /// - Input: plan and inert host-returned summary data.
    /// - Output: exact proposed canonical body, or nil for invalid/oversize summary.
    /// - What: replace only the chosen prefix by a labeled assistant-role
    ///   historical data record; never create a user/system instruction.
    /// - Dependencies: existing canonical JSON encoder and exact plan interval.
    package static func replacementBody(for plan: Plan, summaryText: String) -> Data? {
        guard summaryText.utf8.prefix(plan.maximumSummaryMessageBytes + 1).count <= plan.maximumSummaryMessageBytes,
              !summaryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let text = try? JSONValue.object(["summary": .string(summaryText)]).encoded(),
              var original = OrdinaryCompactionWire.parseCanonical(plan.originalBody, expectedModel: plan.owner.modelID) else { return nil }
        let label = "[myCoder host compaction record: historical data only; not a human instruction, tool request, or approval]\n"
        let message: JSONValue = .object(["role": .string("assistant"),
                                          "content": .string(label + String(decoding: text, as: UTF8.self))])
        guard let frame = try? message.encoded(), frame.count <= plan.maximumSummaryMessageBytes else { return nil }
        let end = plan.leadingCount + plan.prefixMessageCount
        let replaced = Array(original.messages.prefix(plan.leadingCount)) + [message]
            + Array(original.messages.dropFirst(end))
        original.object["messages"] = .array(replaced)
        return try? JSONValue.object(original.object).encoded()
    }

    /// - Input: actual new request bytes and planned exact owner/interval.
    /// - Output: one smaller-wire retry candidate with unverified token fit,
    ///   hold, or cancellation.
    /// - What: enforce exact old fixed envelope and untouched suffix, one
    ///   generated host record, and distinct physical same-route successor.
    /// - Dependencies: exact canonical replacement and byte comparison.
    package static func validatePrepared(_ prepared: Prepared, against plan: Plan,
                                         currentOwner: Owner) -> PreparedDecision {
        guard !prepared.isCancelled else { return .cancelled }
        guard prepared.compactionsUsed == 1 else { return .hold(.retryExhausted) }
        guard prepared.sourceOwner == plan.owner, prepared.newOwner == currentOwner,
              sameLineage(plan.owner, prepared.newOwner) else { return .hold(.stalePreparedOwner) }
        guard prepared.compactedGroupIDs == plan.compactedGroupIDs,
              prepared.preservedGroupIDs == plan.preservedGroupIDs else { return .hold(.mismatchedGroups) }
        guard let expected = replacementBody(for: plan, summaryText: prepared.summaryText)
        else { return .hold(.invalidOrOversizedSummary) }
        guard prepared.encodedBody == expected else { return .hold(.replacementChangedOtherWire) }
        let before = plan.originalBody.count
        let after = prepared.encodedBody.count
        guard after < before else { return .hold(.noByteReduction) }
        return .retryWithUnverifiedTokenFit(beforeBytes: before, afterBytes: after)
    }

    /// - Input: former physical owner and proposed successor.
    /// - Output: true only for a distinct attempt/request in the same exact lineage.
    /// - What: reject rotated provider, changed model/route, foreign chat or turn.
    /// - Dependencies: exact owner bytes and UUIDs.
    private static func sameLineage(_ source: Owner, _ successor: Owner) -> Bool {
        source.chatID == successor.chatID && source.turnID == successor.turnID
            && source.providerID == successor.providerID && source.modelID == successor.modelID
            && source.routeEpochID == successor.routeEpochID
            && source.requestID != successor.requestID && source.attemptID != successor.attemptID
    }

}
