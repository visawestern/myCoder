import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary archived prefix growth planning")
struct OrdinaryArchivedCompactionGrowthPlannerTests {
    private typealias P = OrdinaryEstimatedCompactionFallback
    private typealias A = OrdinaryCompactionArchiveEvidence
    private typealias G = OrdinaryArchivedCompactionGrowthPlanner
    private typealias C = OrdinaryContextOverflowClassifier
    private let endpoint = Data("https://synthetic.invalid/v1/chat/completions".utf8)
    private let chat = Data("chat".utf8)
    private let provider = Data("provider".utf8)
    private let model = Data("model".utf8)

    private func owner(turn: UUID = UUID(), epoch: UUID = UUID()) -> C.Owner {
        .init(chatID: chat, turnID: turn, requestID: UUID(), attemptID: UUID(), routeEpochID: epoch,
              providerID: provider, modelID: model)
    }

    private func sameRouteNewPhysical(_ value: C.Owner) -> C.Owner {
        owner(turn: value.turnID, epoch: value.routeEpochID)
    }

    private func body(groups: Int, changedOld: Bool = false, protectSecond: Bool = false)
        throws -> (Data, P.Layout) {
        var messages: [JSONValue] = [["role":"system","content":"current harness"]]
        var layout: [P.Group] = []
        for i in 1...groups {
            let ask = changedOld && i == 1 ? "changed" : "old user \(i)"
            messages += [["role":"user","content":.string(ask)],
                         ["role":"assistant","content":.string(String(repeating: "verified historical result \(i) ", count: 40))]]
            layout.append(.init(id: Data("group-\(i)".utf8), messageCount: 2,
                state: protectSecond && i == 2 ? .protected : .completed))
        }
        messages.append(["role":"user","content":"current human"])
        let canonical: JSONValue = ["model":"model","messages":.array(messages),"stream":true,"max_tokens":100]
        return (try canonical.encoded(), .init(leadingMessageCount: 1, priorGroups: layout, trailingMessageCount: 1))
    }

    private func receipt(_ owner: C.Owner, _ body: Data) throws -> P.OverflowReceipt {
        let raw = Data(#"{"error":{"code":"context_length_exceeded","type":"invalid_request_error"}}"#.utf8)
        return try #require(C.classify(.httpResponse(.init(owner: owner,
            api: .openAICompatibleChatCompletions, status: 400, body: .complete(raw),
            payloadState: .noAcceptedModelPayload)), currentOwner: owner))
    }

    private func priorArchive() throws -> A.Replacement {
        let past = owner()
        let (wire, layout) = try body(groups: 2)
        let request = P.Request(owner: past, encodedBody: wire, layout: layout,
            limits: .init(maximumSourceBytes: 64_000, maximumSummaryMessageBytes: 2048),
            trigger: .providerOverflow(receipt: try receipt(past, wire), rejectedBody: wire))
        guard case .compact(let plan) = P.decide(request, currentOwner: past) else { throw Fixture.noPlan }
        let summary = "Confirmed first group."
        let prepared = P.Prepared(sourceOwner: past, newOwner: sameRouteNewPhysical(past),
            compactedGroupIDs: plan.compactedGroupIDs, preservedGroupIDs: plan.preservedGroupIDs,
            summaryText: summary, encodedBody: try #require(P.replacementBody(for: plan, summaryText: summary)), compactionsUsed: 1)
        let source = try #require(A.source(request: request, owner: past, logicalRequest: UUID(),
            endpoint: endpoint, dialect: .native))
        return try #require(A.validate(prepared, source: source, request: request, endpoint: endpoint))
    }

    private enum Fixture: Error { case noPlan }

    private func estimate(owner: C.Owner, body: Data, tokens: Int?, capacity: Int = 10_000) -> P.BudgetEvidence {
        guard let tokens else { return .unknown }
        return .conservativeEstimate(.init(owner: owner, encodedBody: body,
            capacity: .explicitUserOverride(tokens: capacity), outputReserve: .encodedMaximum(tokens: 100),
            estimatedPromptTokens: tokens, safetyMarginTokens: 100))
    }

    private struct Candidate {
        let record: A.Replacement
        let archivedOwner: C.Owner
        let rawOwner: C.Owner
        let rawBody: Data
        let archivedBody: Data
        let layout: P.Layout
    }

    private func candidate(postRejection: Bool = false, protected: Bool = false) throws -> Candidate {
        let old = try priorArchive()
        let archivedOwner = owner()
        let rawOwner = postRejection ? sameRouteNewPhysical(archivedOwner) : archivedOwner
        let (raw, layout) = try body(groups: 4, protectSecond: protected)
        let reapplied = try #require(A.reapply(old, owner: archivedOwner, endpoint: endpoint,
            dialect: .native, body: raw, layout: layout))
        return .init(record: old, archivedOwner: archivedOwner, rawOwner: rawOwner,
            rawBody: raw, archivedBody: reapplied, layout: layout)
    }

    private func input(_ c: Candidate, rawTokens: Int?, archivedTokens: Int?, capGroups: Int = 128,
                       used: Int = 0, rejected: Bool = false, archiveCapacity: Int = 10_000) throws -> G.Input {
        let raw = P.Request(owner: c.rawOwner, encodedBody: c.rawBody, layout: c.layout,
            limits: .init(maximumSourceBytes: 64_000, maximumSummaryMessageBytes: 2048, maximumCompactedGroups: capGroups),
            budget: estimate(owner: c.rawOwner, body: c.rawBody, tokens: rawTokens), compactionsUsed: used)
        let invocation: G.Invocation = rejected
            ? .archiveRejected(receipt: try receipt(c.archivedOwner, c.archivedBody), body: c.archivedBody)
            : .beforePost
        return .init(raw: raw, archive: c.record, archiveOwner: c.archivedOwner,
            archiveBody: c.archivedBody, archiveBudget: estimate(owner: c.archivedOwner, body: c.archivedBody,
                tokens: archivedTokens, capacity: archiveCapacity), endpoint: endpoint, dialect: .native, invocation: invocation)
    }

    @Test(arguments: [nil, 5_000] as [Int?])
    func reuseIfUnknownOrBelowCapacityEvenWhenRawEstimateIsNear(archiveEstimate: Int?) throws {
        let c = try candidate()
        let request = try input(c, rawTokens: 9_500, archivedTokens: archiveEstimate)
        guard case .reuse(let reuse) = G.decide(request, currentOwner: c.archivedOwner)
        else { Issue.record("Known safe or unknown reused estimate must not re-summarize old work"); return }
        #expect(reuse.body == c.archivedBody)
        #expect(reuse.layout.leadingMessageCount == c.layout.leadingMessageCount + 1)
        #expect(reuse.layout.priorGroups.map(\.id) == Array(c.layout.priorGroups.dropFirst()).map(\.id))
    }

    @Test func knownNearArchivedBodyChoosesOnlyStrictlyExtendedRawPrefix() throws {
        let c = try candidate()
        let request = try input(c, rawTokens: 9_800, archivedTokens: 9_100)
        guard case .fresh(let fresh) = G.decide(request, currentOwner: c.archivedOwner)
        else { Issue.record("Near-capacity archived body did not extend complete raw history"); return }
        #expect(fresh.request.encodedBody == c.rawBody && fresh.request.trigger == .preflight)
        #expect(fresh.plan.owner == c.rawOwner)
        #expect(fresh.previousGroupIDs == c.record.source.groups.map(\.id))
        #expect(fresh.additionalGroupIDs == [Data("group-2".utf8), Data("group-3".utf8)])
        #expect(fresh.plan.preservedGroupIDs == [Data("group-4".utf8)])
        #expect(fresh.rejectedArchiveOwner == nil)
    }

    @Test func knownNearArchiveCannotResummarizeSamePrefixOrProtectedGroup() throws {
        let c = try candidate()
        let capped = try input(c, rawTokens: 9_800, archivedTokens: 9_100, capGroups: 1)
        guard case .reuse = G.decide(capped, currentOwner: c.archivedOwner)
        else { Issue.record("No actual extra groups; don't repeat an accepted summary"); return }
        let protected = try candidate(protected: true)
        let ineligible = try input(protected, rawTokens: 9_800, archivedTokens: 9_100)
        guard case .reuse = G.decide(ineligible, currentOwner: protected.archivedOwner)
        else { Issue.record("Cannot cross protected raw group to invent growth"); return }
    }

    @Test func rejectedArchiveUsesIndependentKnownRawPreflightNotForgedOverflow() throws {
        let c = try candidate(postRejection: true)
        let request = try input(c, rawTokens: 9_800, archivedTokens: nil, rejected: true)
        guard case .fresh(let fresh) = G.decide(request, currentOwner: c.archivedOwner)
        else { Issue.record("Known larger complete raw plan should be available independent of archived rejection"); return }
        #expect(fresh.request.trigger == .preflight)
        #expect(fresh.request.encodedBody == c.rawBody && fresh.request.encodedBody != c.archivedBody)
        #expect(fresh.request.owner == c.rawOwner && fresh.rejectedArchiveOwner == c.archivedOwner)
        #expect(fresh.request.owner.requestID != c.archivedOwner.requestID)
        #expect(!fresh.additionalGroupIDs.isEmpty)
    }

    @Test func rejectedArchiveUnknownRawOrExhaustedBudgetNeverResendsSameBody() throws {
        let c = try candidate(postRejection: true)
        let unknown = try input(c, rawTokens: nil, archivedTokens: nil, rejected: true)
        #expect(G.decide(unknown, currentOwner: c.archivedOwner) == .hold(.rejectedArchiveNeedsExtendedRawPlan))
        let used = try input(c, rawTokens: 9_800, archivedTokens: nil, used: 1, rejected: true)
        #expect(G.decide(used, currentOwner: c.archivedOwner) == .hold(.compactionAlreadyUsed))
        let same = try candidate(postRejection: false)
        let stale = try input(same, rawTokens: 9_800, archivedTokens: nil, rejected: true)
        #expect(G.decide(stale, currentOwner: same.archivedOwner) == .hold(.staleArchiveRejection))
    }

    @Test func changedEstimateCapacityCannotAuthorizeFreshSummary() throws {
        let c = try candidate()
        let mismatched = try input(c, rawTokens: 9_800, archivedTokens: 7_500, archiveCapacity: 8_000)
        guard case .reuse = G.decide(mismatched, currentOwner: c.archivedOwner)
        else { Issue.record("Cross-capacity estimates cannot authorize extended summary"); return }
    }
}
