import Foundation
import MyCoderCore
import MyCoderStorage

/// Exact scene/visit identity of a passive saved-history presentation, never
/// the operational history, selected model, command, tool or send context.
package struct PassiveVisualHistoryScope: Equatable, Sendable {
    package let owner: ChatTurnDisplayPolicy.Owner
    package let projectRoot: String
    package let sessionDirectory: String
    package let hydrationVisitID: UUID
    package let sourceRevision: UUID

    package init(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String, sessionDirectory: String,
                 hydrationVisitID: UUID, sourceRevision: UUID) {
        self.owner = owner
        self.projectRoot = projectRoot
        self.sessionDirectory = sessionDirectory
        self.hydrationVisitID = hydrationVisitID
        self.sourceRevision = sourceRevision
    }

    /// - Input: exact passive scene/visit identities.
    /// - Output: true only for the same byte-exact visit and revision.
    /// - What: canonical Unicode spellings must never alias persisted ownership.
    /// - Dependencies: UUID and String.UTF8View.
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner.windowID == rhs.owner.windowID && lhs.owner.displayGeneration == rhs.owner.displayGeneration
            && lhs.owner.chatID.utf8.elementsEqual(rhs.owner.chatID.utf8)
            && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
            && lhs.sessionDirectory.utf8.elementsEqual(rhs.sessionDirectory.utf8)
            && lhs.hydrationVisitID == rhs.hydrationVisitID && lhs.sourceRevision == rhs.sourceRevision
    }
}

/// One read-only visual row, not a fabricated Message. Text uses the same
/// ordinary display sanitizer and part-over-fallback precedence; any missing
/// heavy part/oversize/status metadata remains explicitly unresolved.
package struct PassiveVisualHistoryRow: Sendable {
    package let index: Int
    package let position: LocalDisplayHistoryPosition
    package let role: MessageRole
    package let visibleTexts: [String]
    package let persistedIsFinished: Bool
    package let persistedIsStreaming: Bool
    package let persistedWasInterrupted: Bool?
    package let needsMaterialization: Bool
    package let receipt: PassiveVisualHistoryRowReceipt
    package let canReadVisibleTextIndividually: Bool

    package var messageID: String { position.id }
    package var timestamp: Date { Date(timeIntervalSince1970: TimeInterval(position.createdAt)) }
    package var visibleText: String? { visibleTexts.isEmpty ? nil : visibleTexts.joined(separator: "\n\n") }
}

package struct PassiveVisualHistoryPage: Sendable {
    package let rows: [PassiveVisualHistoryRow]
    package let olderCursor: PassiveVisualHistoryCursor?
    package let newerCursor: PassiveVisualHistoryCursor?
}

package struct PassiveVisualHistoryAdjacentPrefix: Sendable {
    package let page: PassiveVisualHistoryPage
    package let receipt: PassiveVisualHistoryAdjacentPrefixReceipt
}

/// Immutable narrowly scoped read source for one scene. The UI owner retains
/// and rechecks the current scope/source at publication after any async read.
/// This source never owns a canonical feed, cursor to active history, user
/// action, lazy part hydration, model context or scroll/timer authority.
package final class PassiveVisualHistorySource: Sendable {
    package struct Opening: Sendable {
        package let scope: PassiveVisualHistoryScope
        package let interval: PassiveVisualHistoryInterval
        fileprivate let sourceID: UUID
    }

    /// Same persisted interval with a newly verified current presentation revision.
    /// This remains metadata only; native navigation must authorize its own move.
    package struct OrdinaryContinuation: Sendable {
        package let opening: Opening
        package let plan: PassiveVisualHistoryOrdinaryNavigationPlan
    }

    package let sceneID: UUID
    private let bridge: DatabaseBridge
    private let sourceID = UUID()

    /// - Input: explicit native scene UUID and its existing database bridge.
    /// - Output: independent immutable read source; no global fallback.
    /// - What: binds the source instance to the same scene and bridge.
    /// - Dependencies: DatabaseBridge, UUID.
    package init(sceneID: UUID, bridge: DatabaseBridge) {
        self.sceneID = sceneID
        self.bridge = bridge
    }

    /// - Input: exact scene session, project, saved directory, visit and source revision.
    /// - Output: metadata-only logical interval or nil if it cannot be proven.
    /// - What: never expands the canonical store or reads hidden payload.
    /// - Dependencies: exact bound bridge and prepared database generation.
    package func open(scope: PassiveVisualHistoryScope) throws -> Opening? {
        guard scope.owner.windowID == sceneID, !scope.owner.chatID.isEmpty,
              scope.projectRoot.utf8.count <= 4096, !scope.projectRoot.utf8.contains(0),
              let generation = bridge.db.startupReadReceipt,
              let interval = try bridge.db.openPassiveVisualHistory(
                sessionID: scope.owner.chatID, projectRoot: scope.projectRoot,
                sessionDirectory: scope.sessionDirectory,
                expectedGeneration: generation),
              bridge.db.startupReadReceipt == generation else { return nil }
        return .init(scope: scope, interval: interval, sourceID: sourceID)
    }

    /// - Input: opening and still-current immutable scene scope.
    /// - Output: exact source/visit/generation and observed write epoch match.
    /// - What: cheap serialized stamp recheck immediately before user-visible
    ///   publication; not permission to act or a body/row read.
    /// - Dependencies: exact scope and DatabaseManager stamp check.
    package func isCurrent(opening: Opening, currentScope: PassiveVisualHistoryScope) throws -> Bool {
        guard matches(opening: opening, currentScope: currentScope) else { return false }
        return try bridge.db.isPassiveVisualHistoryCurrent(opening.interval)
    }

    /// - Input: this source's opening, current owner-verified scope, direction and exact issued cursor.
    /// - Output: bounded saved visual page or nil for stale/foreign/unavailable data.
    /// - What: preserve raw persistence flags and logical IDs, sanitize only
    ///   selected visible prose, never synthesize missing full Message state.
    /// - Dependencies: DatabaseManager passive page, exact scene/visit and generation.
    package func readPage(opening: Opening, currentScope: PassiveVisualHistoryScope,
                          direction: PassiveVisualHistoryPageDirection, cursor: PassiveVisualHistoryCursor? = nil,
                          rowLimit: Int = 20, includePreviewText: Bool = true) throws -> PassiveVisualHistoryPage? {
        guard matches(opening: opening, currentScope: currentScope),
              let page = try bridge.db.readPassiveVisualHistoryPage(interval: opening.interval,
                direction: direction, cursor: cursor, rowLimit: rowLimit, includePreviewText: includePreviewText),
              bridge.db.startupReadReceipt == opening.interval.generation else { return nil }
        let rows = page.rows.compactMap(Self.visualRow)
        guard rows.count == page.rows.count else { return nil }
        return .init(rows: rows, olderCursor: page.olderCursor, newerCursor: page.newerCursor)
    }

    /// - Input: Explicit older navigation from a page with no unread latest-ten prefix.
    /// - Output: Adjacent saved rows bound to this visit.
    /// - What: Keep older reads independent of canonical chat and the initial latest-ten range.
    /// - Dependencies: DatabaseManager.readEarlierInlinePage.
    package func readEarlierInlinePage(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                       before first: PassiveVisualHistoryRowReceipt, count: Int,
                                       includePreviewText: Bool = true) throws -> PassiveVisualHistoryPage? {
        guard matches(opening: opening, currentScope: currentScope),
              let page = try bridge.db.readEarlierInlinePage(interval: opening.interval, before: first, count: count,
                includePreviewText: includePreviewText),
              bridge.db.startupReadReceipt == opening.interval.generation else { return nil }
        let rows = page.rows.compactMap(Self.visualRow)
        return rows.count == count ? .init(rows: rows, olderCursor: nil, newerCursor: nil) : nil
    }

    /// - Input: the source opening, current scene scope and a row receipt issued by a saved page.
    /// - Output: that one bounded visible row or nil for stale, foreign or ineligible input.
    /// - What: read only its independently bounded saved prose, preserving exact
    ///   identity and unresolved hidden data; no Message, action, canonical feed or network.
    /// - Dependencies: exact scene/visit, prepared stamp and DatabaseManager row read.
    package func readRow(opening: Opening, currentScope: PassiveVisualHistoryScope,
                         receipt: PassiveVisualHistoryRowReceipt) throws -> PassiveVisualHistoryRow? {
        guard matches(opening: opening, currentScope: currentScope),
              let row = try bridge.db.readPassiveVisualHistoryRow(interval: opening.interval, receipt: receipt),
              bridge.db.startupReadReceipt == opening.interval.generation else { return nil }
        return Self.visualRow(row)
    }

    /// - Input: original exact opening, current scene scope, actual bounded raw resident tail.
    /// - Output: one adjacent saved predecessor page and opaque local navigation receipt.
    /// - What: source-side metadata-only exact suffix proof, then bounded earlier
    ///   visible prose. No duplicate resident bodies, canonical mutation or network.
    /// - Dependencies: same owner/visit, DatabaseManager adjacent prefix read.
    package func readAdjacentPrefix(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                   residentSuffix: [PassiveVisualHistoryResidentKey],
                                   residentWindowStart: Int, rowLimit: Int = 40, includePreviewText: Bool = true)
        throws -> PassiveVisualHistoryAdjacentPrefix? {
        guard matches(opening: opening, currentScope: currentScope),
              let adjacent = try bridge.db.readPassiveVisualHistoryAdjacentPrefix(interval: opening.interval,
                residentSuffix: residentSuffix, residentWindowStart: residentWindowStart, rowLimit: rowLimit,
                includePreviewText: includePreviewText),
              bridge.db.startupReadReceipt == opening.interval.generation else { return nil }
        let rows = adjacent.page.rows.compactMap(Self.visualRow)
        guard rows.count == adjacent.page.rows.count else { return nil }
        let page = PassiveVisualHistoryPage(rows: rows, olderCursor: adjacent.page.olderCursor,
                                            newerCursor: adjacent.page.newerCursor)
        return .init(page: page, receipt: adjacent.receipt)
    }

    /// - Input: exact still-current opening, issued adjacent receipt, real local prepared page and resident feed.
    /// - Output: true only if that exact contiguous page may materialize for explicit UI navigation.
    /// - What: the caller must still authorize its scene and native anchor. No
    ///   canonical write or action dispatch occurs here; timestamps from lite
    ///   Message are not treated as persisted SQLite keys.
    /// - Dependencies: owner scope, persisted receipt and current write stamp.
    package func authorizesPreparedPage(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                        receipt: PassiveVisualHistoryAdjacentPrefixReceipt,
                                        currentResident: [Message], prepared: PreparedOlderPage,
                                        currentWindowStart: Int?) throws -> Bool {
        guard matches(opening: opening, currentScope: currentScope),
              (1...60).contains(currentResident.count), prepared.fresh.count == receipt.rowCount,
              currentResident.allSatisfy({ !$0.isStreaming && $0.pendingApprovalID == nil && $0.pendingApprovals.isEmpty }),
              prepared.fresh.allSatisfy({ !$0.isStreaming }) else { return false }
        return try bridge.db.authorizesPassiveVisualHistoryPreparedPage(interval: opening.interval, receipt: receipt,
            currentResident: Self.residentKeys(currentResident), currentWindowStart: currentWindowStart,
            preparedPrefix: Self.residentKeys(prepared.fresh), preparedStart: prepared.start,
            preparedHasMore: prepared.hasMore)
    }

    /// - Input: the already-owned raw canonical message array, never a folded display.
    /// - Output: lightweight exact ordered ID/role keys with no content or timestamp assumption.
    /// - What: preserve IDs byte-for-byte; fresh persisted position proof is separate.
    /// - Dependencies: MessageRole.
    package static func residentKeys(_ messages: [Message]) -> [PassiveVisualHistoryResidentKey] {
        messages.map { message in
            let role: String
            switch message.role {
            case .user: role = "user"
            case .assistant: role = "assistant"
            case .system: role = "system"
            }
            return .init(id: message.id, role: role)
        }
    }

    /// - Input: exact current opening, raw resident keys and absolute local window start.
    /// - Output: a proven latest-ten boundary or one bounded metadata-only local navigation receipt.
    /// - What: no resident/proposed message bodies, preview row synthesis, network or action.
    /// - Dependencies: exact scene/visit and DatabaseManager ordinary navigation plan.
    package func prepareOrdinaryNavigation(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                           residentSuffix: [PassiveVisualHistoryResidentKey],
                                           residentWindowStart: Int, rowLimit: Int = 40)
        throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        guard matches(opening: opening, currentScope: currentScope) else { return nil }
        return try bridge.db.preparePassiveVisualHistoryOrdinaryNavigation(interval: opening.interval,
            residentSuffix: residentSuffix, residentWindowStart: residentWindowStart, rowLimit: rowLimit)
    }

    /// - Input: prior opening and issued page, exact same visit and actual newly advanced raw keys.
    /// - Output: current revision-bound opening and another bounded adjacent plan, or nil.
    /// - What: only an exact previously proven full sequence can advance the
    ///   stored frontier; no new history COUNT, owner switch or body reread.
    /// - Dependencies: bound source instance, exact visit, prepared write epoch.
    package func resumeOrdinaryNavigation(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                           previousReceipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                                           residentSuffix: [PassiveVisualHistoryResidentKey],
                                           residentWindowStart: Int, rowLimit: Int = 40)
        throws -> OrdinaryContinuation? {
        let stable = PassiveVisualHistoryScope(owner: currentScope.owner, projectRoot: currentScope.projectRoot,
            sessionDirectory: currentScope.sessionDirectory, hydrationVisitID: currentScope.hydrationVisitID,
            sourceRevision: opening.scope.sourceRevision)
        guard matches(opening: opening, currentScope: stable),
              let plan = try bridge.db.continuePassiveVisualHistoryOrdinaryNavigation(interval: opening.interval,
                previousReceipt: previousReceipt, residentSuffix: residentSuffix,
                residentWindowStart: residentWindowStart, rowLimit: rowLimit),
              bridge.db.startupReadReceipt == opening.interval.generation else { return nil }
        let current = Opening(scope: currentScope, interval: opening.interval, sourceID: sourceID)
        return .init(opening: current, plan: plan)
    }

    /// - Input: fresh current opening and actual large already-resident raw keys/start.
    /// - Output: one fresh bounded ordinary page or exact current logical boundary.
    /// - What: exceptional explicit recovery when a previous epoch cannot
    ///   authorize continuation. Revalidate the complete resident tail in
    ///   bounded metadata chunks, not a body reread or automatic retry.
    /// - Dependencies: exact scene/visit, fresh source and prepared DB epoch.
    package func recoverOrdinaryNavigation(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                            residentSuffix: [PassiveVisualHistoryResidentKey],
                                            residentWindowStart: Int, rowLimit: Int = 40)
        throws -> PassiveVisualHistoryOrdinaryNavigationPlan? {
        guard matches(opening: opening, currentScope: currentScope) else { return nil }
        return try bridge.db.recoverPassiveVisualHistoryOrdinaryNavigation(interval: opening.interval,
            residentSuffix: residentSuffix, residentWindowStart: residentWindowStart, rowLimit: rowLimit)
    }

    /// - Input: actual local prepared page, exact current raw feed and ordinary navigation receipt.
    /// - Output: true only for the unchanged source/owner and exact preceding rows.
    /// - What: a separately validated native and user-navigation gate must still
    ///   authorize application. No canonical write or active dispatch here.
    /// - Dependencies: current scope, raw metadata and exact stored receipt.
    package func authorizesOrdinaryPreparedPage(opening: Opening, currentScope: PassiveVisualHistoryScope,
                                                receipt: PassiveVisualHistoryOrdinaryNavigationReceipt,
                                                currentResident: [Message], prepared: PreparedOlderPage,
                                                currentWindowStart: Int?) throws -> Bool {
        guard matches(opening: opening, currentScope: currentScope),
              !currentResident.isEmpty, (1...40).contains(prepared.fresh.count),
              prepared.fresh.count == receipt.rowCount,
              currentResident.allSatisfy({ !$0.isStreaming && $0.pendingApprovalID == nil && $0.pendingApprovals.isEmpty }),
              prepared.fresh.allSatisfy({ !$0.isStreaming }) else { return false }
        return try bridge.db.authorizesPassiveVisualHistoryOrdinaryNavigation(interval: opening.interval, receipt: receipt,
            currentResident: Self.residentKeys(currentResident), currentWindowStart: currentWindowStart,
            preparedPrefix: Self.residentKeys(prepared.fresh), preparedStart: prepared.start,
            preparedHasMore: prepared.hasMore)
    }

    /// - Input: exact source-owned opening and current scene scope.
    /// - Output: true only for this instance, visit and prepared generation.
    /// - What: compare persisted identity in exact bytes.
    /// - Dependencies: source UUID, scope equality and prepared receipt.
    private func matches(opening: Opening, currentScope: PassiveVisualHistoryScope) -> Bool {
        opening.sourceID == sourceID && currentScope == opening.scope
            && currentScope.owner.windowID == sceneID
            && opening.interval.sessionID.utf8.elementsEqual(currentScope.owner.chatID.utf8)
            && opening.interval.sessionDirectory.utf8.elementsEqual(currentScope.sessionDirectory.utf8)
            && opening.interval.projectRoot.utf8.elementsEqual(currentScope.projectRoot.utf8)
            && bridge.db.startupReadReceipt == opening.interval.generation
    }

    /// - Input: bounded exact storage row, with optional admitted prose.
    /// - Output: read-only display row or nil for unknown role.
    /// - What: preserve ordinary text-part precedence and explicit unresolved
    ///   complex state; absent interruption metadata is not success evidence.
    /// - Dependencies: MessageContentSanitizerLogic, MessageRole.
    private static func visualRow(_ row: PassiveVisualHistoryStoredRow) -> PassiveVisualHistoryRow? {
        let role: MessageRole
        switch row.role {
        case "user": role = .user
        case "assistant": role = .assistant
        case "system": role = .system
        default: return nil
        }
        let texts = row.fallback.map {
            MessageContentSanitizerLogic.displayTexts(partTexts: row.textParts, fallback: $0)
        } ?? []
        let suppressedText = texts.isEmpty && (row.fallback?.isEmpty == false || row.textParts.contains { !$0.isEmpty })
        return .init(index: row.index, position: row.position, role: role, visibleTexts: texts,
            persistedIsFinished: row.finished, persistedIsStreaming: row.streaming,
            persistedWasInterrupted: row.hasMetadata ? nil : false,
            needsMaterialization: row.needsMaterialization || suppressedText,
            receipt: row.receipt, canReadVisibleTextIndividually: row.canReadVisibleTextIndividually)
    }
}
