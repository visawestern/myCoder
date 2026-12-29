import Foundation
import MyCoderCore
import MyCoderStorage

/// The actual full ordinary transport is explicitly installed by prepared
/// durable history. There is no default activation for point/routed/API callers.
/// One session belongs to one engine turn and retains a transient summary only
/// for matching raw chronology and matching physical route. Saved rows stay raw.
@MainActor
package final class OrdinaryDirectCompactionSession {
    package typealias Policy = OrdinaryEstimatedCompactionFallback
    package typealias Recovery = OrdinaryCompactionRecovery
    package typealias Layout = @MainActor @Sendable ([DirectChatMessage]) -> Policy.Layout?
    package typealias RecoveryAuthorization = @MainActor @Sendable (RotationTarget) throws -> Void
    package typealias CapacityEvidence = @MainActor @Sendable (RotationTarget) -> Policy.Capacity

    private let chatID: Data
    private let turnID: UUID
    private let visitID: UUID
    private let layoutForRaw: Layout
    private let authorizeRecovery: RecoveryAuthorization
    private let quotaProviders: [CustomProvider]
    private let quotaDefaults: UserDefaults
    private let capacityEvidence: CapacityEvidence?
    private let archive: OrdinaryCompactionArchiveSessionBinding?
    private var completionOnly = Set<RouteKey>()

    private enum Dialect: Equatable { case stream, completion }
    private struct RouteKey: Hashable {
        let provider: Data
        let model: Data
        let endpoint: Data
        init(_ target: RotationTarget) {
            provider = Data(target.providerID.utf8)
            model = Data(target.model.utf8)
            endpoint = Data(target.baseURL.utf8)
        }
    }
    private var retained: Retained?
    private var running = false
    private var archiveGrowthConsumed = false

    private struct Retained {
        let targetProvider: Data
        let targetModel: Data
        let endpoint: Data
        let leading: Int
        let rawPrefixCount: Int
        let rawPrefix: Data
        let replacement: DirectChatMessage
        let groupIDs: [Data]
        let previousArchive: OrdinaryCompactionArchiveEvidence.Replacement?
    }

    /// - Input: H05 owner-fenced full-history proof, per-turn identities,
    ///   exact layout validator and independent current recovery route fence.
    /// - Output: caller-owned actual transport session.
    /// - What: no state is activated until the verified B + H06 actual binder
    ///   constructs this object; no defaults/profile lookup in this constructor.
    /// - Dependencies: H05 ordinary history and live route authorization.
    package init(chatID: Data, turnID: UUID, visitID: UUID,
                 layout: @escaping Layout, authorizeRecovery: @escaping RecoveryAuthorization,
                 quotaProviders: [CustomProvider], quotaDefaults: UserDefaults,
                 capacityEvidence: CapacityEvidence? = nil, archive: OrdinaryCompactionArchiveSessionBinding? = nil) {
        self.chatID = chatID
        self.turnID = turnID
        self.visitID = visitID
        self.layoutForRaw = layout
        self.authorizeRecovery = authorizeRecovery
        self.quotaProviders = quotaProviders
        self.quotaDefaults = quotaDefaults
        self.capacityEvidence = capacityEvidence
        self.archive = archive
    }

    /// - Input: actual engine request and chosen physical direct target.
    /// - Output: one ordinary result (possibly through one bounded recovery)
    ///   or a terminal local failure. Never falls through to legacy trimming.
    /// - What: initial ordinary send is wholly unchanged without evidence;
    ///   a structured current rejection enters the existing recovery service.
    /// - Dependencies: B exact raw layout and actual streaming adapter.
    func run(request: TurnRequest, attempt: DirectTransportAttempt,
             continuation: DirectTransportAttempt.Sink) async throws -> DirectChatResult {
        try Task.checkCancellation()
        guard !running, !chatID.isEmpty, let provider = attempt.providerID, !provider.isEmpty,
              let originalLayout = layoutForRaw(request.messages) else { throw OrdinaryCompactionInterrupted() }
        running = true
        defer { running = false }
        let target = RotationTarget(providerID: provider, baseURL: attempt.baseURL,
                                    apiKey: attempt.apiKey, model: attempt.model)
        let prepared = try applyRetained(to: request.messages, layout: originalLayout, target: target)
        guard let actualURL = URL(string: DirectRequestDispatch.completionURL(target.baseURL))
        else { throw OrdinaryCompactionInterrupted() }
        let endpoint = Data(actualURL.absoluteString.utf8)
        let key = RouteKey(target)
        let dialect: Dialect = completionOnly.contains(key) ? .completion : .stream
        let logicalID = UUID()
        let routeEpoch = UUID()
        do {
            return try await sendLogicalRound(dialect: dialect, projection: prepared, target: target,
                endpoint: endpoint, logicalID: logicalID, routeEpoch: routeEpoch,
                preflight: request.ordinaryIteration == .normal,
                dispatchReason: request.ordinaryIteration == .confirmedOutputContinuation ? .reportedOutputLimitTail : nil,
                request: request, attempt: attempt, continuation: continuation)
        } catch let fallback as OrdinaryUnsupportedWireRoute
            where dialect == .stream && request.ordinaryIteration == .normal && [405, 501].contains(fallback.status) {
            // Only explicit method/implementation rejection permits one same
            // full-message completion. A native/tool or input-error 400 is
            // not proof that an SSE dialect is unsupported.
            let completionProjection = try applyRetained(to: request.messages, layout: originalLayout, target: target)
            let result = try await sendLogicalRound(dialect: .completion, projection: completionProjection, target: target,
                endpoint: endpoint, logicalID: logicalID, routeEpoch: routeEpoch, preflight: false,
                dispatchReason: .completionFallback, request: request, attempt: attempt, continuation: continuation)
            completionOnly.insert(key)
            return result
        }
    }

    /// - Input: one immutable physical route/layout and logical attempt identity.
    /// - Output: actual model result or typed terminal refusal.
    /// - What: choose bounded evidence-based preflight, classify raw rejection
    ///   and forbid context recovery for an already authorized output tail.
    /// - Dependencies: Policy, physical dispatcher and current owner.
    private func sendLogicalRound(dialect: Dialect, projection: Projection, target: RotationTarget,
                                  endpoint: Data, logicalID: UUID, routeEpoch: UUID, preflight: Bool,
                                  dispatchReason: OrdinaryAttemptDiagnostics.DispatchReason?, request: TurnRequest, attempt: DirectTransportAttempt,
                                  continuation: DirectTransportAttempt.Sink) async throws -> DirectChatResult {
        let owner = Recovery.Owner(chatID: chatID, turnID: turnID, requestID: UUID(), attemptID: UUID(),
            routeEpochID: routeEpoch, providerID: Data(target.providerID.utf8), modelID: Data(target.model.utf8))
        let capacity = capacityEvidence?(target) ?? OrdinaryDirectCompactionBudget.explicitCapacity(
            target: target, defaults: quotaDefaults)
        var current = projection
        if preflight, retained == nil, let archive {
            current = try await archivedProjection(archive, raw: projection, owner: owner, target: target,
                endpoint: endpoint, capacity: capacity, dialect: dialect, request: request, attempt: attempt)
        }
        let messages = current.messages
        let body = try canonical(messages, attempt: attempt, tools: request.tools, dialect: dialect)
        let source = Recovery.Scope(mode: .normal, routeKind: .directOpenAICompatible, owner: owner,
            visitID: visitID, logicalRequestID: logicalID, historyRevision: body)
        let evidence = OrdinaryDirectCompactionBudget.evidence(owner: owner, body: body, capacity: capacity)
        if preflight, retained == nil {
            let policy = Policy.Request(owner: owner, encodedBody: body, layout: current.layout,
                limits: Self.policyLimits, budget: evidence, trigger: .preflight)
            if case .compact = Policy.decide(policy, currentOwner: owner) {
                // The current route has a known conservative planning budget.
                // No initial ordinary POST or generic trim precedes this summary.
                return try await recover(source: source, sourceMessages: messages, layout: current.layout,
                    invocation: .beforePost, evidence: evidence, dialect: dialect, target: target, endpoint: endpoint,
                    request: request, attempt: attempt, continuation: continuation)
            }
        }
        let physical = OrdinaryPhysicalStreamAttempt(source: source, expectedBody: body, endpoint: endpoint,
            diagnosticDispatchReason: dispatchReason)
        do {
            return try await sendPhysical(dialect: dialect, request: request, messages: messages,
                attempt: attempt, physical: physical, continuation: continuation)
        } catch {
            try Task.checkCancellation()
            // A confirmed output tail is its own bounded physical iteration.
            // Any failure/EOF stops without rotating, re-summarizing, copying
            // the prior partial into a fresh answer, or guessing a new tail.
            if request.ordinaryIteration == .confirmedOutputContinuation {
                if error is DirectStreamContinuationRefused || error is DirectStreamPartialReplyInterrupted { throw error }
                throw DirectStreamPartialReplyInterrupted()
            }
            if let failure = physical.capturedFailure,
               OrdinaryContextOverflowClassifier.classify(failure.observation, currentOwner: owner) != nil {
                // An archive accepted by a previous user turn can grow once,
                // but a summary already made in THIS turn cannot grow again.
                if let retained {
                    guard let archived = retained.previousArchive, let archive, !archiveGrowthConsumed,
                          retained.targetProvider == owner.providerID, retained.targetModel == owner.modelID,
                          retained.endpoint == Data(target.baseURL.utf8),
                          let rawLayout = layoutForRaw(request.messages) else { throw OrdinaryCompactionInterrupted() }
                    let rawBody = try canonical(request.messages, attempt: attempt, tools: request.tools, dialect: dialect)
                    guard let proposal = OrdinaryArchivedOverflowProposal.prepare(rejected: source, failure: failure,
                        archive: archived, rawBody: rawBody, rawLayout: rawLayout, capacity: capacity,
                        limits: Self.policyLimits, endpoint: endpoint, dialect: archive.wireDialect)
                    else { throw OrdinaryCompactionInterrupted() }
                    archiveGrowthConsumed = true
                    return try await recover(source: proposal.proposed, sourceMessages: request.messages,
                        layout: rawLayout, invocation: .beforePost, evidence: proposal.fresh.request.budget,
                        dialect: dialect, target: target, endpoint: endpoint, request: request, attempt: attempt,
                        continuation: continuation, archiveProposal: proposal)
                }
                return try await recover(source: source, sourceMessages: messages, layout: current.layout,
                    invocation: .failedPost(failure), evidence: evidence, dialect: dialect, target: target,
                    endpoint: endpoint, request: request, attempt: attempt, continuation: continuation)
            }
            if let status = physical.rejectedHTTPStatus, [400, 405, 413, 422, 501].contains(status) {
                throw OrdinaryUnsupportedWireRoute(status: status)
            }
            if dialect == .completion {
                // The one alternate dialect is bounded even when its network
                // response is malformed or unavailable. Do not probe SSE again.
                throw OrdinaryCompactionInterrupted()
            }
            throw error
        }
    }

    private static let policyLimits = Policy.Limits(maximumSourceBytes: 262_144, maximumSummaryMessageBytes: 16_384)

    private struct Projection {
        let messages: [DirectChatMessage]
        let layout: Policy.Layout
    }

    /// - Input: exact raw chronology, verified layout and chosen physical route.
    /// - Output: same-route compact checkpoint or original messages.
    /// - What: revalidate immutable prefix bytes/IDs before substituting host checkpoint.
    /// - Dependencies: retained scope, canonical message serializer.
    private func applyRetained(to raw: [DirectChatMessage], layout: Policy.Layout,
                               target: RotationTarget) throws -> Projection {
        guard let retained else { return .init(messages: raw, layout: layout) }
        // A different provider still receives the original precise history;
        // it never receives a synthetic summary from another physical route.
        guard retained.targetProvider == Data(target.providerID.utf8),
              retained.targetModel == Data(target.model.utf8),
              retained.endpoint == Data(target.baseURL.utf8) else {
            return .init(messages: raw, layout: layout)
        }
        let prefix = Array(raw.prefix(retained.rawPrefixCount))
        guard prefix.count == retained.rawPrefixCount, try wireMessages(prefix) == retained.rawPrefix,
              layout.leadingMessageCount == retained.leading,
              Array(layout.priorGroups.prefix(retained.groupIDs.count)).map(\.id) == retained.groupIDs
        else { throw OrdinaryCompactionInterrupted() }
        let messages = Array(raw.prefix(retained.leading)) + [retained.replacement]
            + Array(raw.dropFirst(retained.rawPrefixCount))
        let mapped = Policy.Layout(leadingMessageCount: retained.leading + 1,
            priorGroups: Array(layout.priorGroups.dropFirst(retained.groupIDs.count)),
            trailingMessageCount: layout.trailingMessageCount, retainLatestGroups: layout.retainLatestGroups)
        return .init(messages: messages, layout: mapped)
    }

    /// - Input: raw logical messages and exact physical attempt envelope.
    /// - Output: canonical serialized bytes.
    /// - What: encode actual stream/completion body without changing order.
    /// - Dependencies: DirectChatClient.requestBody.
    private func canonical(_ messages: [DirectChatMessage], attempt: DirectTransportAttempt,
                           tools: [ToolSchema]?, dialect: Dialect) throws -> Data {
        try DirectChatClient.requestBody(model: attempt.model, messages: messages,
            parameters: attempt.parameters, stream: dialect == .stream, tools: tools).encoded()
    }

    /// - Input: Bound ordinary H05 turn, exact raw canonical projection, route and capacity.
    /// - Output: Verified old archive frame or raw projection for independent fresh growth.
    /// - What: Keep all old raw bytes, validate current scope before and after storage, no fake input rejection.
    /// - Dependencies: Archive binding, pure archived growth planner, exact transport encoder.
    private func archivedProjection(_ archive: OrdinaryCompactionArchiveSessionBinding, raw: Projection,
                                    owner: Recovery.Owner, target: RotationTarget, endpoint: Data,
                                    capacity: Policy.Capacity, dialect: Dialect, request: TurnRequest,
                                    attempt: DirectTransportAttempt) async throws -> Projection {
        // Owner-bound raw sends may continue in a background chat. The
        // stricter visible-visit recovery fence is required for actual archive
        // substitution/growth, not merely an empty read-only journal lookup.
        try attempt.authorizeDispatch?()
        let body = try canonical(raw.messages, attempt: attempt, tools: request.tools, dialect: dialect)
        let record = try await archive.reapply(physicalOwner: owner, endpoint: endpoint, body: body, layout: raw.layout)
        try Task.checkCancellation()
        try attempt.authorizeDispatch?()
        guard let record else { return raw }
        try authorizeRecovery(target)
        let rawRequest = Policy.Request(owner: owner, encodedBody: body, layout: raw.layout,
            limits: Self.policyLimits, budget: OrdinaryDirectCompactionBudget.evidence(owner: owner, body: body, capacity: capacity))
        let reusedEvidence = OrdinaryDirectCompactionBudget.evidence(owner: owner, body: record.encodedBody, capacity: capacity)
        let planner = OrdinaryArchivedCompactionGrowthPlanner.decide(
            .init(raw: rawRequest, archive: record.replacement, archiveOwner: owner, archiveBody: record.encodedBody,
                  archiveBudget: reusedEvidence, endpoint: endpoint, dialect: archive.wireDialect, invocation: .beforePost),
            currentOwner: owner)
        switch planner {
        case .useRawPolicy, .fresh: return raw
        case .cancelled: throw CancellationError()
        case .hold: throw OrdinaryCompactionInterrupted()
        case .reuse(let choice):
            let selected = try projectReplacement(expectedBody: choice.body, original: raw.messages,
                leading: raw.layout.leadingMessageCount, attempt: attempt, tools: request.tools, dialect: dialect)
            let groupIDs = record.replacement.source.groups.map(\.id)
            let prefix = try wireMessages(Array(raw.messages.prefix(selected.rawPrefixCount)))
            retained = .init(targetProvider: owner.providerID, targetModel: owner.modelID,
                endpoint: Data(target.baseURL.utf8), leading: raw.layout.leadingMessageCount,
                rawPrefixCount: selected.rawPrefixCount, rawPrefix: prefix, replacement: selected.replacement,
                groupIDs: groupIDs, previousArchive: record.replacement)
            return .init(messages: selected.messages, layout: choice.layout)
        }
    }

    /// - Input: exact original message objects.
    /// - Output: canonical messages array independent of route envelope.
    /// - What: compare native calls/parts/results, not text-only equality.
    /// - Dependencies: DirectChatClient.requestBody.
    private func wireMessages(_ messages: [DirectChatMessage]) throws -> Data {
        let wire = DirectChatClient.requestBody(model: "wire-projection", messages: messages, stream: true)
        guard let array = wire["messages"], array.arrayValue != nil else { throw OrdinaryCompactionInterrupted() }
        return try array.encoded()
    }

    /// - Input: selected dialect, immutable history and physical capability.
    /// - Output: one actual admitted stream/completion result.
    /// - What: prevent inner recursion, retaining route and explicit quota state.
    /// - Dependencies: DirectTransportAttempt, exact physical permit.
    private func sendPhysical(dialect: Dialect, request: TurnRequest, messages: [DirectChatMessage],
                              attempt: DirectTransportAttempt, physical: OrdinaryPhysicalStreamAttempt,
                              continuation: DirectTransportAttempt.Sink) async throws -> DirectChatResult {
        var single = attempt
        single.ordinaryCompaction = nil
        single.ordinaryPhysical = physical
        single.ordinaryQuotaProviders = quotaProviders
        single.ordinaryQuotaDefaults = quotaDefaults
        var exact = request
        exact.messages = messages
        if dialect == .completion {
            return try await single.sendOrdinaryCompletion(exact, physical: physical, providers: quotaProviders,
                                                           defaults: quotaDefaults, to: continuation)
        }
        return try await single.send(exact, to: continuation)
    }

    /// - Input: exact current source, validated layout, trigger and route.
    /// - Output: one accepted compact successor or typed terminal hold.
    /// - What: bind summary/retry permits to transient owner CAS; retain raw history.
    /// - Dependencies: OrdinaryDirectCompactionHook, physical adapters.
    private func recover(source: Recovery.Scope, sourceMessages: [DirectChatMessage], layout: Policy.Layout,
                         invocation: OrdinaryDirectCompactionHook.Invocation, evidence: Policy.BudgetEvidence,
                         dialect: Dialect, target: RotationTarget,
                         endpoint: Data, request: TurnRequest, attempt: DirectTransportAttempt,
                         continuation: DirectTransportAttempt.Sink,
                         archiveProposal: OrdinaryArchivedOverflowProposal? = nil) async throws -> DirectChatResult {
        let fence = ScopeFence(source: archiveProposal?.rejected ?? source, target: target, authorize: {
            try attempt.authorizeDispatch?()
            try self.authorizeRecovery(target)
        })
        if let proposal = archiveProposal {
            guard invocation == .beforePost, source == proposal.proposed,
                  layout == proposal.fresh.request.layout, evidence == proposal.fresh.request.budget,
                  fence.advance(proposal.rejected, proposal.proposed) else { throw OrdinaryCompactionInterrupted() }
        }
        let capture = OrdinaryCompactionLegacyGate.Capture(mode: .normal, routeKind: .directOpenAICompatible,
            perRoleRouting: false, sessionID: chatID, providerID: source.owner.providerID,
            modelID: source.owner.modelID, endpoint: Data(target.baseURL.utf8),
            visitID: source.visitID, routeEpochID: source.owner.routeEpochID)
        let admission = OrdinaryCompactionLegacyGate.Admission(captured: capture, current: capture,
            path: .fullHistoryWithBoundedRecovery(capture))
        let output = SuccessorOutput()
        let journal = archive?.journal(endpoint: endpoint)
        let budget = Recovery.AttemptBudget(source: source)
        let summaryReason: OrdinaryAttemptDiagnostics.DispatchReason
        switch invocation {
        case .beforePost: summaryReason = .ordinaryPreflightSummary
        case .failedPost: summaryReason = .ordinaryOverflowSummary
        }
        let outcome = await OrdinaryDirectCompactionHook.handle(.init(admission: admission, source: source,
            body: source.historyRevision, layout: layout,
            limits: Self.policyLimits, budget: evidence,
            invocation: invocation, compactionsUsed: 0), attemptBudget: budget,
            summaryLimits: .init(maximumEncodedRequestBytes: 524_288, maxOutputTokens: 2_048,
                maximumReturnedTextBytes: 12_288), currentScope: { fence.current() },
            advance: { fence.advance($0, $1) }, summarize: { command, permit in
                try await self.sendSummary(command: command, permit: permit, target: target, endpoint: endpoint,
                    attempt: attempt, dispatchReason: summaryReason)
            }, retry: { command, permit in
                guard archiveProposal?.permits(command) != false else { throw OrdinaryCompactionInterrupted() }
                let successor = try self.projectReplacement(expectedBody: command.expectedBody, original: sourceMessages,
                    leading: layout.leadingMessageCount, attempt: attempt, tools: request.tools, dialect: dialect)
                let physical = OrdinaryPhysicalStreamAttempt(source: command.successor, expectedBody: command.expectedBody,
                    endpoint: endpoint, permit: permit, diagnosticDispatchReason: .ordinaryCompactionSuccessor)
                let result = try await self.sendPhysical(dialect: dialect, request: request, messages: successor.messages, attempt: attempt,
                    physical: physical, continuation: continuation)
                guard physical.wasClaimed, physical.verifiedResponse != nil, result.reportedProviderError == nil else {
                    return .init(successor: command.successor, postedBody: command.expectedBody, status: .failed)
                }
                output.result = result
                output.replacement = successor.replacement
                output.rawPrefixCount = successor.rawPrefixCount
                return .init(successor: command.successor, postedBody: command.expectedBody, status: .accepted)
            }, journal: journal?.hooks)
        if case .recovery(.successorAccepted) = outcome {
            // Physical success is already accepted; unconfirmed persistence stays consumed.
        } else { await journal?.abandonIfReserved() }
        switch outcome {
        case .recovery(.successorAccepted(let receipt)):
            guard let result = output.result, let replacement = output.replacement,
                  let count = output.rawPrefixCount else { throw OrdinaryCompactionInterrupted() }
            if receipt.archiveStatus == .unconfirmed, attempt.diagnostics.isEnabled() {
                attempt.diagnostics.log("Ordinary compaction archive checkpoint unconfirmed; physical successor accepted once.")
            }
            let prefix = try wireMessages(Array(sourceMessages.prefix(count)))
            retained = .init(targetProvider: source.owner.providerID, targetModel: source.owner.modelID,
                endpoint: Data(target.baseURL.utf8), leading: layout.leadingMessageCount,
                rawPrefixCount: count, rawPrefix: prefix, replacement: replacement,
                groupIDs: receipt.compactedGroupIDs, previousArchive: nil)
            return result
        case .cancelled, .recovery(.cancelled): throw CancellationError()
        default: throw OrdinaryCompactionInterrupted()
        }
    }

    /// - Input: bounded host summary command, one-post permit and same target.
    /// - Output: typed clean summary reply or actual physical failure.
    /// - What: use actual quota/preflight and body permit after authorization;
    ///   summary never emits ordinary chat/tool events.
    /// - Dependencies: DirectChatClient.send and OrdinaryCompactionPostPermit.
    private func sendSummary(command: OrdinaryCompactionSummary.Command, permit: OrdinaryCompactionPostPermit,
                             target: RotationTarget, endpoint: Data, attempt: DirectTransportAttempt,
                             dispatchReason: OrdinaryAttemptDiagnostics.DispatchReason) async throws -> OrdinaryCompactionSummary.Reply {
        let physical = OrdinaryPhysicalStreamAttempt(source: command.source, expectedBody: command.expectedBody,
            endpoint: endpoint, permit: permit, diagnosticDispatchReason: dispatchReason)
        let result = try await DirectChatClient.send(baseURL: target.baseURL, apiKey: target.apiKey,
            providerID: target.providerID, model: command.model, messages: command.messages,
            parameters: command.parameters, tools: nil, transport: attempt.fallbackTransport,
            quotaGate: attempt.quotaGate, quotaProviders: quotaProviders, quotaDefaults: quotaDefaults,
            authorizeDispatch: {
                try permit.authorize()
                try attempt.authorizeDispatch?()
            },
            usageRecorder: attempt.usageRecorder, diagnostics: attempt.diagnostics,
            diagnosticDispatchReason: dispatchReason, ordinaryPhysical: physical)
        guard physical.wasClaimed, physical.verifiedResponse != nil else { throw OrdinaryCompactionInterrupted() }
        return .fromDirectResult(result, command: command, postedBody: command.expectedBody)
    }

    private struct SuccessorProjection {
        let messages: [DirectChatMessage]
        let replacement: DirectChatMessage
        let rawPrefixCount: Int
    }

    /// - Input: exact canonical candidate from the already-validated policy.
    /// - Output: original message objects and one host summary frame only.
    /// - What: do not roundtrip native calls/attachments through a lossy parser.
    ///   Re-encode actual objects; require exact byte equality before networking.
    /// - Dependencies: canonical requestBody encoder.
    private func projectReplacement(expectedBody: Data, original: [DirectChatMessage], leading: Int,
                                   attempt: DirectTransportAttempt, tools: [ToolSchema]?, dialect: Dialect) throws -> SuccessorProjection {
        guard let obj = JSONValue.parsedIfJSON(expectedBody),
              let array = obj["messages"]?.arrayValue, array.count <= original.count,
              leading >= 0, leading < array.count, let content = array[leading]["content"]?.stringValue,
              array[leading]["role"]?.stringValue == "assistant" else { throw OrdinaryCompactionInterrupted() }
        let removed = original.count - array.count + 1
        let end = leading + removed
        guard removed > 0, end <= original.count else { throw OrdinaryCompactionInterrupted() }
        let replacement = DirectChatMessage(role: "assistant", content: content)
        let result = Array(original.prefix(leading)) + [replacement] + Array(original.dropFirst(end))
        guard try canonical(result, attempt: attempt, tools: tools, dialect: dialect) == expectedBody
        else { throw OrdinaryCompactionInterrupted() }
        return .init(messages: result, replacement: replacement, rawPrefixCount: end)
    }

    @MainActor private final class SuccessorOutput {
        var result: DirectChatResult?
        var replacement: DirectChatMessage?
        var rawPrefixCount: Int?
    }

    @MainActor private final class ScopeFence {
        private var scope: Recovery.Scope
        private let target: RotationTarget
        private let authorize: DirectRequestDispatch.Authorization
        init(source: Recovery.Scope, target: RotationTarget, authorize: @escaping DirectRequestDispatch.Authorization) {
            self.scope = source
            self.target = target
            self.authorize = authorize
        }
        /// - Input: none; live captured route authorization.
        /// - Output: current scope or nil if stopped/stale.
        /// - What: recheck authorization each time, no storage mutation.
        /// - Dependencies: Task and captured authorize callback.
        func current() -> Recovery.Scope? {
            do {
                try Task.checkCancellation()
                try authorize()
                return scope
            } catch {
                return nil
            }
        }
        /// - Input: exact old/new physical owner scopes.
        /// - Output: true only for current same-provider/model source advance.
        /// - What: update transient dispatch authority, not the chat.
        /// - Dependencies: current scope and captured route bytes.
        func advance(_ source: Recovery.Scope, _ successor: Recovery.Scope) -> Bool {
            guard current() == source, source.owner.providerID == Data(target.providerID.utf8),
                  source.owner.modelID == Data(target.model.utf8) else { return false }
            scope = successor
            return true
        }
    }
}
