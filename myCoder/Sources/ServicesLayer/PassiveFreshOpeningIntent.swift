import Foundation
import MyCoderCore
import MyCoderStorage

/// One visit's explicit initial-tail intent, never a claim about physical
/// viewport geometry. A passive panel owns this non-observable value.
package struct PassiveFreshOpeningIntent {
    package typealias Owner = ChatTurnDisplayPolicy.Owner

    package struct Scope: Equatable, Sendable {
        package let owner: Owner
        package let projectRoot: String
        package let hydrationVisitID: UUID
        package let openingID: UUID

        package init(owner: Owner, projectRoot: String, hydrationVisitID: UUID, openingID: UUID) {
            self.owner = owner
            self.projectRoot = projectRoot
            self.hydrationVisitID = hydrationVisitID
            self.openingID = openingID
        }
    }

    /// Facts sampled by the real opening owner, both before the local read
    /// and again before the first nonempty body. No remembered bottom latch.
    package struct Conditions {
        package let isLocal: Bool
        package let hasCachedOrMergedRows: Bool
        package let hasPublishedNonemptyBody: Bool
        package let hasInteraction: Bool
        package let hasFocusOrSeek: Bool
        package let hasLiveOrUnsavedRows: Bool

        package init(isLocal: Bool, hasCachedOrMergedRows: Bool, hasPublishedNonemptyBody: Bool,
                     hasInteraction: Bool, hasFocusOrSeek: Bool, hasLiveOrUnsavedRows: Bool) {
            self.isLocal = isLocal
            self.hasCachedOrMergedRows = hasCachedOrMergedRows
            self.hasPublishedNonemptyBody = hasPublishedNonemptyBody
            self.hasInteraction = hasInteraction
            self.hasFocusOrSeek = hasFocusOrSeek
            self.hasLiveOrUnsavedRows = hasLiveOrUnsavedRows
        }

        package var permitsFreshOpening: Bool {
            isLocal && !hasCachedOrMergedRows && !hasPublishedNonemptyBody
                && !hasInteraction && !hasFocusOrSeek && !hasLiveOrUnsavedRows
        }
    }

    package struct Proof {
        package let scope: Scope
        package let sourceRevision: UUID
        package let databaseGeneration: DatabaseStartupReadReceipt
        package let coverage: PassiveStructuralSpanReceipt.OpeningCoverage
    }

    private var pending: Scope?
    private var completedSourceRevision: UUID?
    private var lastOpeningVisit: UUID?

    package init() {}

    /// - Input: real opening scope, prior hydration visit, current opening facts.
    /// - Output: whether an unpainted distinct local opening can be considered.
    /// - What: no repeat opening within one visit; clear stale pending identity.
    /// - Dependencies: owner scene, hydration visit, opening identity.
    package mutating func begin(
        scope: Scope, previousVisitID: UUID?, conditions: Conditions
    ) -> Bool {
        cancel()
        guard scope.hydrationVisitID != previousVisitID,
              scope.hydrationVisitID != lastOpeningVisit,
              !scope.owner.chatID.isEmpty, !scope.projectRoot.isEmpty,
              conditions.permitsFreshOpening else { return false }
        lastOpeningVisit = scope.hydrationVisitID
        pending = scope
        return true
    }

    /// - Input: exact owning completion after the original local load/markers.
    /// - Output: true only when recording the first completed source revision.
    /// - What: bind the read to one actual publication; no later A→B→A reuse.
    /// - Dependencies: exact pending scope and one-shot completion.
    package mutating func complete(scope: Scope, sourceRevision: UUID) -> Bool {
        guard let pending, Self.sameScope(pending, scope), completedSourceRevision == nil else { return false }
        completedSourceRevision = sourceRevision
        return true
    }

    /// - Input: exact opening scope whose real nonempty body was published.
    /// - Output: none; no future first-frame admission for this opening.
    /// - What: a prior frame, even if later remounted, cannot become fresh.
    /// - Dependencies: current opening identity.
    package mutating func noteNonemptyPublication(scope: Scope) {
        if let pending, Self.sameScope(pending, scope) { cancel() }
    }

    /// - Input: none; called on interaction, focus, source switch or cancellation.
    /// - Output: none; clear the one-shot authority.
    /// - What: a deferred read cannot revive an invalidated opening.
    /// - Dependencies: pending opening identity.
    package mutating func cancel() {
        pending = nil
        completedSourceRevision = nil
    }

    /// - Input: same actual cold local opening, exact original lite read and
    ///   final canonical raw/display snapshots before first publication.
    /// - Output: one immutable structural proof, or nil and canonical fallback.
    /// - What: consume once, recheck identity, source freshness, DB generation,
    ///   protections and structural suffix; preserve all canonical values.
    /// - Dependencies: exact read origin and passive structural receipt.
    package mutating func consume(
        scope: Scope, sourceRevision: UUID, conditions: Conditions, eager: Bool,
        databaseGeneration: DatabaseStartupReadReceipt?,
        read: PassiveOpeningTailRead, raw: [Message], canonical: ChatFeedSnapshot,
        protectedRawIDs: Set<String>
    ) -> Proof? {
        consumeValidated(scope: scope, sourceRevision: sourceRevision, conditions: conditions, admitted: eager,
                         databaseGeneration: databaseGeneration, read: read, raw: raw, canonical: canonical,
                         protectedRawIDs: protectedRawIDs)
    }

    /// - Input: the same original cold raw60 read, exact write epoch and current lazy body.
    /// - Output: one first-presentation proof without a physical-bottom claim.
    /// - What: no new SQL payload, cap expansion, or hiding a split/missing latest request group.
    /// - Dependencies: real bounded local opening result and existing full lite-source validation.
    package mutating func consumeLazy(
        scope: Scope, sourceRevision: UUID, conditions: Conditions,
        databaseGeneration: DatabaseStartupReadReceipt?, result: PassiveLocalOpeningReadResult,
        currentEpoch: LocalHistoryNavigatorMetadataEpoch?, raw: [Message], canonical: ChatFeedSnapshot,
        protectedRawIDs: Set<String>
    ) -> Proof? {
        let admitted = result.isBoundedLazyOpening && raw.count == ChatWindowLogic.initialTail
            && result.request.sessionID.utf8.elementsEqual(scope.owner.chatID.utf8)
            && result.request.openingID == scope.openingID && result.request.hydrationVisitID == scope.hydrationVisitID
            && result.storageEpoch != nil && result.storageEpoch == currentEpoch
        return consumeValidated(scope: scope, sourceRevision: sourceRevision, conditions: conditions, admitted: admitted,
                                databaseGeneration: databaseGeneration, read: result.read, raw: raw, canonical: canonical,
                                protectedRawIDs: protectedRawIDs)
    }

    /// - Input: separately verified eager or bounded-lazy initial authority.
    /// - Output: common exact one-shot source/coverage proof, or nil.
    /// - What: consume once even on an ineligible mode; never approve incomplete groups.
    /// - Dependencies: existing same-read byte and protected-set checks.
    private mutating func consumeValidated(
        scope: Scope, sourceRevision: UUID, conditions: Conditions, admitted: Bool,
        databaseGeneration: DatabaseStartupReadReceipt?,
        read: PassiveOpeningTailRead, raw: [Message], canonical: ChatFeedSnapshot, protectedRawIDs: Set<String>
    ) -> Proof? {
        guard let pending, Self.sameScope(pending, scope) else { return nil }
        let completed = completedSourceRevision
        cancel()
        guard completed == sourceRevision, conditions.permitsFreshOpening, admitted,
              raw.count <= 250, canonical.count <= 250,
              protectedRawIDs.isEmpty,
              let databaseGeneration, let witness = read.witness,
              witness.databaseGeneration == databaseGeneration,
              let coverage = PassiveStructuralSpanReceipt.validateFreshOpeningTail(
                  read: read, raw: raw, displayed: canonical, owner: scope.owner,
                  projectRoot: scope.projectRoot, revision: sourceRevision, protectedIDs: protectedRawIDs
              ), !coverage.hiddenDisplayedIDs.isEmpty else { return nil }
        return Proof(scope: scope, sourceRevision: sourceRevision,
                     databaseGeneration: databaseGeneration, coverage: coverage)
    }

    /// - Input: two opening scopes.
    /// - Output: true only for the same owner/root/visit/opening.
    /// - What: compares chat and root as exact UTF-8 identities.
    /// - Dependencies: scope and exact.
    package static func sameScope(_ a: Scope, _ b: Scope) -> Bool {
        a.owner == b.owner && exact(a.owner.chatID, b.owner.chatID)
            && exact(a.projectRoot, b.projectRoot)
            && a.hydrationVisitID == b.hydrationVisitID && a.openingID == b.openingID
    }

    /// - Input: original lite message and current canonical message.
    /// - Output: true only for the identical original lite copy.
    /// - What: compare exact source fields and ordered parts, not hashes.
    /// - Dependencies: unmodified lite state and equivalentPart.
    static func sameLiteSource(_ before: Message, _ after: Message) -> Bool {
        before.timestamp == after.timestamp && samePersistedLiteSource(before, after)
    }

    /// - Input: stored lite rows decoded in separate visits.
    /// - Output: exact lite payload parity, retaining the tool snapshot identity fence.
    /// - What: DatabaseBridge constructs Message with a fresh Date() on each lite read.
    ///   The resident row keeps its original date. A same-read proof also requires that date.
    /// - Dependencies: decodeLiteMessageRows and unmodified local messages.
    static func samePersistedLiteSource(_ before: Message, _ after: Message) -> Bool {
        guard exact(before.id, after.id), before.role == after.role,
              exact(before.content, after.content),
              exact(before.reasoning, after.reasoning),
              exactList(before.reasoningSegments, after.reasoningSegments),
              before.isFinished == after.isFinished, before.wasInterrupted == after.wasInterrupted,
              !before.isStreaming, !after.isStreaming, exactSendInfo(before.sendInfo, after.sendInfo),
              before.recordedLocalPreparationAttempts == after.recordedLocalPreparationAttempts,
              exactOptional(before.contextSummary, after.contextSummary),
              exactToolResultMeta(before.toolResultMeta, after.toolResultMeta),
              before.liteToolResultSnapshotID == after.liteToolResultSnapshotID,
              let oldParts = before.litePartRecordIDs, let newParts = after.litePartRecordIDs,
              exactList(oldParts, newParts), before.parts.count == after.parts.count,
              isUnmodifiedLiteState(before), isUnmodifiedLiteState(after) else { return false }
        return zip(before.parts, after.parts).allSatisfy { equivalentPart($0.0, $0.1) }
    }

    /// - Input: optional decoded send records from the same lite row.
    /// - Output: exact metadata field parity, including UTF-8 spelling.
    /// - What: synthesized String equality can equate distinct persisted bytes.
    /// - Dependencies: MessageSendInfo, exactOptional and exactList.
    private static func exactSendInfo(_ a: MessageSendInfo?, _ b: MessageSendInfo?) -> Bool {
        switch (a, b) {
        case let (x?, y?):
            return exactOptional(x.modelID, y.modelID) && exactOptional(x.providerID, y.providerID)
                && x.temperature == y.temperature && x.topP == y.topP && x.maxTokens == y.maxTokens
                && exactOptional(x.systemPrompt, y.systemPrompt) && exactOptional(x.variant, y.variant)
                && exactList(x.tools, y.tools) && x.sentAt == y.sentAt
                && exactRecordedCollection(x.recordedContextCollection, y.recordedContextCollection)
        case (nil, nil):
            return true
        default:
            return false
        }
    }

    /// - Input: optional stored context collection observations.
    /// - Output: parity of all stored fields, including exact raw mode bytes.
    /// - What: absent, changed or canonically equivalent aliases cannot revive an old proof.
    /// - Dependencies: RecordedContextCollectionFact and exact UTF-8 equality.
    private static func exactRecordedCollection(_ a: RecordedContextCollectionFact?, _ b: RecordedContextCollectionFact?) -> Bool {
        switch (a, b) {
        case let (x?, y?):
            return exact(x.modeRaw, y.modeRaw) && x.enteredPointCollection == y.enteredPointCollection
                && x.observedAt == y.observedAt
        case (nil, nil): return true
        default: return false
        }
    }

    /// - Input: known lite tool-result metadata dictionaries.
    /// - Output: true only for exact stored call keys, values and scalar facts.
    /// - What: sort by UTF-8 bytes; never use canonical-equivalent String lookup.
    /// - Dependencies: ToolResultMeta and byte-exact equality.
    private static func exactToolResultMeta(_ a: [String: ToolResultMeta], _ b: [String: ToolResultMeta]) -> Bool {
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        let left = a.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        let right = b.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        return zip(left, right).allSatisfy { x, y in
            exact(x.key, y.key) && exact(x.value.callID, y.value.callID)
                && x.value.hasStoredResult == y.value.hasStoredResult && x.value.length == y.value.length
        }
    }

    /// - Input: one local lite message.
    /// - Output: true if no operational/live fields were added.
    /// - What: reject enriched or active rows before passive hiding.
    /// - Dependencies: original lite reader defaults.
    private static func isUnmodifiedLiteState(_ row: Message) -> Bool {
        // These properties are absent in the persisted lite reader. Do not
        // authorize hiding a row enriched by a live or unrelated source.
        row.serverID == nil && row.agentName == nil && row.toolCalls == nil
            && row.action == nil && row.files == nil && row.command == nil
            && row.tokensAdded == nil && row.tokensRemoved == nil && row.attachedImages == nil
            && row.usage == nil && row.rawResponses == nil && row.reasoningStartedAt == nil
            && row.reasoningEndedAt == nil && row.toolProgress.cards.isEmpty
            && row.pendingApprovalID == nil && row.pendingApprovalTool == nil
            && row.pendingApprovalMessage == nil && !row.pendingApprovalIsDestructive
            && row.pendingApprovals.isEmpty && !row.isServeThinkingPlaceholder
    }

    /// - Input: two already-read lite parts in the same position.
    /// - Output: exact content and case parity without decoding or hydration.
    /// - What: compare bytes and actual context report fields, not identifiers.
    /// - Dependencies: MessagePartContent and exact.
    private static func equivalentPart(_ a: MessagePartContent, _ b: MessagePartContent) -> Bool {
        switch (a, b) {
        case let (.text(x), .text(y)), let (.reasoning(x), .reasoning(y)),
             let (.compiledContext(x), .compiledContext(y)), let (.orchestratorNote(x), .orchestratorNote(y)):
            return exact(x, y)
        case let (.toolCall(n1, a1, r1, id1), .toolCall(n2, a2, r2, id2)):
            return exact(n1, n2) && exact(a1, a2) && exactOptional(r1, r2) && exactOptional(id1, id2)
        case let (.image(b1, m1), .image(b2, m2)):
            return exact(b1, b2) && exact(m1, m2)
        case let (.routeInfo(x), .routeInfo(y)):
            return exactList(x, y)
        case (.stepStart, .stepStart), (.stepFinish, .stepFinish):
            return true
        case let (.contextAssembly(x), .contextAssembly(y)):
            guard exact(x.summary, y.summary), x.durationMilliseconds == y.durationMilliseconds,
                  x.entries.count == y.entries.count else { return false }
            return zip(x.entries, y.entries).allSatisfy { left, right in
                exact(left.id, right.id) && exact(left.key, right.key) && exact(left.title, right.title)
                    && exact(left.request, right.request) && exact(left.processing, right.processing)
                    && exact(left.result, right.result) && left.status == right.status
                    && left.durationMilliseconds == right.durationMilliseconds
            }
        default:
            return false
        }
    }

    /// - Input: two source strings.
    /// - Output: true only if ordered UTF-8 bytes match.
    /// - What: reject canonically equivalent but differently stored source.
    /// - Dependencies: String UTF-8 equality.
    private static func exact(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

    /// - Input: two ordered list of text values collections.
    /// - Output: matching byte-exact values.
    /// - What: preserve sequence and nil identity.
    /// - Dependencies: UTF-8 equality.
    private static func exactList(_ a: [String], _ b: [String]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { exact($0.0, $0.1) }
    }

    /// - Input: two optional text value collections.
    /// - Output: matching byte-exact values.
    /// - What: preserve sequence and nil identity.
    /// - Dependencies: UTF-8 equality.
    private static func exactOptional(_ a: String?, _ b: String?) -> Bool {
        switch (a, b) {
        case let (x?, y?): return exact(x, y)
        case (nil, nil): return true
        default: return false
        }
    }
}
