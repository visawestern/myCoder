import Foundation
import MyCoderCore
import MyCoderStorage

/// Validates a local structural history span against the actual raw and
/// displayed snapshots already owned by one passive presentation. Never
/// reconstructs Message, changes a store, or infers success from terminal flags.
package enum PassiveStructuralSpanReceipt {
    package static let userAnchorLimit = 10
    package typealias Owner = ChatTurnDisplayPolicy.Owner

    package struct Row: Sendable {
        package let id: String
        package let role: String
        package let content: String
        package let reasoning: String
        package let finished: Bool
        package let streaming: Bool
        package let protected: Bool
    }

    /// Temporary immutable input across the asynchronous SQL read. The caller
    /// must bind revision to this exact source publication, including parts,
    /// not just ID-count; no persisted content or preview is replaced here.
    package struct Capture: Sendable {
        package let owner: Owner
        package let revision: UUID
        package let projectRoot: String
        fileprivate let raw: [Row]
        fileprivate let displayedIDs: [String]
        fileprivate let protectedIDs: Set<String>
    }

    /// The validated result owns only IDs and storage positions, not message
    /// bodies. The preceding cursor denotes the SQL span, not a command to
    /// page storage before the canonical hidden rows have been shown.
    package struct Receipt: Equatable, Sendable {
        package let owner: Owner
        package let revision: UUID
        package let projectRoot: String
        package let canonicalRawIDs: [String]
        package let canonicalDisplayedIDs: [String]
        package let latestUserAnchors: [LocalDisplayHistoryPosition]
        package let upper: LocalDisplayHistoryPosition
        package let earlierCursor: LocalDisplayHistoryPosition?
        package let hiddenRawIDs: [String]
        package let hiddenDisplayedIDs: [String]
    }

    /// Exact coverage of the original LIMIT tail only. No earlier cursor
    /// can be inferred from a fixed message count.
    package struct OpeningCoverage {
        package let owner: Owner
        package let projectRoot: String
        package let revision: UUID
        package let canonicalRawIDs: [String]
        package let canonicalDisplayedIDs: [String]
        package let latestUserAnchors: [LocalDisplayHistoryPosition]
        package let hiddenRawIDs: [String]
        package let hiddenDisplayedIDs: [String]
    }

    /// - Input: actual same-SELECT positional witness and identical final raw
    ///   and displayed canonical lite snapshots.
    /// - Output: structural coverage for a separately authorized fresh opening.
    /// - What: no guessed cursor or replacement message, no second SQL query.
    /// - Dependencies: typed storage witness, exact source capture.
    static func validateFreshOpeningTail(
        read: PassiveOpeningTailRead, raw: [Message], displayed: ChatFeedSnapshot,
        owner: Owner, projectRoot: String, revision: UUID, protectedIDs: Set<String>,
        returningToResidentTail: Bool = false
    ) -> OpeningCoverage? {
        guard let witness = read.witness, exact(owner.chatID, witness.sessionID),
              let current = capture(raw: raw, displayed: displayed, owner: owner,
                                    projectRoot: projectRoot, revision: revision, protectedIDs: protectedIDs),
              let requested = capture(raw: read.messages, displayed: displayed, owner: owner,
                                      projectRoot: projectRoot, revision: revision, protectedIDs: protectedIDs),
              sameCapture(requested, current), witness.positions.count == raw.count,
              witness.limit >= raw.count, witness.limit <= 250,
              zip(witness.positions, current.raw).allSatisfy({ exact($0.0.id, $0.1.id) }),
              zip(read.messages, raw).allSatisfy({
                  returningToResidentTail ? PassiveFreshOpeningIntent.samePersistedLiteSource($0.0, $0.1)
                                          : PassiveFreshOpeningIntent.sameLiteSource($0.0, $0.1)
              }),
              raw.first?.role == .user else { return nil }
        let anchors = zip(witness.positions, current.raw).filter { $0.1.role == "user" }.map(\.0)
        guard anchors.count > userAnchorLimit,
              let prefix = structuralPrefix(current: current, anchors: anchors) else { return nil }
        return OpeningCoverage(owner: owner, projectRoot: projectRoot, revision: revision,
                               canonicalRawIDs: current.raw.map(\.id), canonicalDisplayedIDs: current.displayedIDs,
                               latestUserAnchors: prefix.latest, hiddenRawIDs: prefix.hiddenRaw,
                               hiddenDisplayedIDs: prefix.hiddenDisplayed)
    }

    /// - Input: exact raw and displayed snapshot, passive owner/revision and protections.
    /// - Output: temporary receipt; invalid/disjoint identities fail closed.
    /// - What: all canonical user anchors survive display folding; visible assistant
    ///   IDs may be an ordered subsequence. Message content remains in the caller.
    /// - Dependencies: MessageRole, immutable snapshots.
    package static func capture(
        raw: [Message], displayed: ChatFeedSnapshot, owner: Owner, projectRoot: String, revision: UUID,
        protectedIDs: Set<String>
    ) -> Capture? {
        guard !owner.chatID.isEmpty, !raw.isEmpty,
              raw.allSatisfy({ !$0.id.isEmpty }),
              Set(raw.map(\.id)).count == raw.count,
              protectedIDs.isSubset(of: Set(raw.map(\.id))) else { return nil }
        let rows = raw.map { message in
            Row(id: message.id, role: roleName(message.role), content: message.content,
                reasoning: message.reasoning, finished: message.isFinished,
                streaming: message.isStreaming,
                protected: protectedIDs.contains(message.id) || message.isStreaming
                    || message.pendingApprovalID != nil || !message.pendingApprovals.isEmpty)
        }
        // Walk once: a filtered assistant may disappear, but a user anchor
        // cannot disappear or be reordered. Role and ID must match the raw row.
        var displayIndex = 0
        for row in rows {
            if displayIndex < displayed.messages.count,
               exact(row.id, displayed.messages[displayIndex].id) {
                guard row.role == roleName(displayed.messages[displayIndex].role) else { return nil }
                displayIndex += 1
            } else if row.role == "user" {
                return nil
            }
        }
        guard displayIndex == displayed.messages.count,
              displayed.messages.last?.id == displayed.lastMessageID,
              displayed.separators.count == displayed.count else { return nil }
        return Capture(owner: owner, revision: revision, projectRoot: projectRoot, raw: rows,
                       displayedIDs: displayed.messages.map(\.id), protectedIDs: protectedIDs)
    }

    /// - Input: a latest local SQL span requested for ALL canonical user anchors,
    ///   captured request and freshly sampled current passive source.
    /// - Output: exact full canonical coverage and eligible contiguous hidden prefix.
    /// - What: an exact latest-ten suffix alone cannot prove a retained/merged
    ///   earlier canonical prefix is contiguous. Require every current raw row to
    ///   match the single storage span, before selecting the last ten anchors.
    /// - Dependencies: LocalDisplayHistorySpan, exact byte order, Capture.
    package static func validateCanonicalTailSpan(
        span: LocalDisplayHistorySpan, requested: Capture, current: Capture
    ) -> Receipt? {
        guard sameCapture(requested, current),
              exact(span.sessionID, current.owner.chatID), !span.upperIsExclusive,
              let upper = span.upper, let first = span.rows.first, let last = span.rows.last,
              positionEqual(upper, last.position), span.rows.count == current.raw.count,
              span.rows.allSatisfy({ exact($0.sessionID, span.sessionID) }),
              orderedUniqueStorageRows(span.rows),
              zip(current.raw, span.rows).allSatisfy({ persistedMatches($0.0, $0.1) }) else { return nil }
        if let cursor = span.earlierCursor {
            guard first.role == "user", positionEqual(cursor, first.position) else { return nil }
        }
        guard let prefix = structuralPrefix(current: current, anchors: span.userAnchors) else { return nil }
        return Receipt(owner: current.owner, revision: current.revision, projectRoot: current.projectRoot,
                       canonicalRawIDs: current.raw.map(\.id), canonicalDisplayedIDs: current.displayedIDs,
                       latestUserAnchors: prefix.latest, upper: upper, earlierCursor: span.earlierCursor,
                       hiddenRawIDs: prefix.hiddenRaw, hiddenDisplayedIDs: prefix.hiddenDisplayed)
    }

    /// - Input: exact current canonical capture and its ordered user positions.
    /// - Output: latest anchors and safe contiguous hidden raw/display prefix.
    /// - What: share the same protected whole-group boundary for both proofs.
    /// - Dependencies: safeHiddenEnd and exact displayed order.
    private static func structuralPrefix(current: Capture, anchors: [LocalDisplayHistoryPosition])
        -> (latest: [LocalDisplayHistoryPosition], hiddenRaw: [String], hiddenDisplayed: [String])? {
        let latest = Array(anchors.suffix(userAnchorLimit))
        let retainedStart: Int
        if anchors.count > userAnchorLimit {
            guard let firstRetained = latest.first,
                  let index = current.raw.firstIndex(where: { exact($0.id, firstRetained.id) }) else { return nil }
            retainedStart = index
        } else {
            retainedStart = 0
        }
        let hiddenEnd = safeHiddenEnd(current.raw, before: retainedStart)
        let hiddenIDs = current.raw.prefix(hiddenEnd).map(\.id)
        let hiddenSet = Set(hiddenIDs)
        let visiblePrefix = current.displayedIDs.prefix { hiddenSet.contains($0) }
        guard !current.displayedIDs.dropFirst(visiblePrefix.count).contains(where: {
            hiddenSet.contains($0)
        }) else { return nil }
        return (latest, hiddenIDs, Array(visiblePrefix))
    }

    /// - Input: complete canonical-tail span, request and current source.
    /// - Output: same exact coverage proof as the explicit canonical validator.
    /// - What: rejects a latest-only suffix when the canonical prefix is not proved.
    /// - Dependencies: validateCanonicalTailSpan.
    package static func validate(
        span: LocalDisplayHistorySpan, requested: Capture, current: Capture
    ) -> Receipt? {
        validateCanonicalTailSpan(span: span, requested: requested, current: current)
    }

    /// - Input: raw prefix before the oldest retained persisted user anchor.
    /// - Output: eligible contiguous whole-user-group prefix boundary.
    /// - What: never hides an unanchored or protected group, including pending approval/stream.
    /// - Dependencies: Row.
    private static func safeHiddenEnd(_ raw: [Row], before retainedStart: Int) -> Int {
        guard retainedStart > 0, raw[0].role == "user", raw[retainedStart].role == "user" else { return 0 }
        var groupStart = 0
        var hiddenEnd = 0
        for index in 1...retainedStart where index == retainedStart || raw[index].role == "user" {
            guard !raw[groupStart..<index].contains(where: \.protected) else { return hiddenEnd }
            hiddenEnd = index
            groupStart = index
        }
        return hiddenEnd
    }

    /// - Input: temporary read request and newly sampled current capture.
    /// - Output: true only when owner, publication revision, displayed IDs and
    ///   raw structural/protection values still exactly match.
    /// - What: a same-ID source-content change invalidates the result, independently of ID order.
    /// - Dependencies: exact String UTF-8 equality.
    private static func sameCapture(_ a: Capture, _ b: Capture) -> Bool {
        a.owner == b.owner && exact(a.owner.chatID, b.owner.chatID) && exact(a.projectRoot, b.projectRoot)
            && a.revision == b.revision && a.raw.count == b.raw.count
            && a.protectedIDs == b.protectedIDs
            && a.displayedIDs.count == b.displayedIDs.count
            && zip(a.displayedIDs, b.displayedIDs).allSatisfy { exact($0.0, $0.1) }
            && zip(a.raw, b.raw).allSatisfy {
                let (x, y) = $0
                return exact(x.id, y.id) && x.role == y.role
                    && exact(x.content, y.content) && exact(x.reasoning, y.reasoning)
                    && x.finished == y.finished && x.streaming == y.streaming && x.protected == y.protected
            }
    }

    /// - Input: actual raw canonical row and persisted message-table row.
    /// - Output: exact matching storage values, excluding DB timestamp/metadata not in canonical rows.
    /// - What: finished is compared solely as a stale-read guard, never completion/success.
    /// - Dependencies: LocalDisplayHistorySpanRow.
    private static func persistedMatches(_ raw: Row, _ row: LocalDisplayHistorySpanRow) -> Bool {
        exact(raw.id, row.position.id) && raw.role == row.role
            && exact(raw.content, row.content) && exact(raw.reasoning, row.reasoning ?? "")
            && raw.finished == row.persistedIsFinished
    }

    /// - Input: ordered SQL rows from the atomic span.
    /// - Output: valid nonempty identities and strictly increasing storage positions.
    /// - What: timestamp ties are resolved by rowid, never by arbitrary row ID order.
    /// - Dependencies: LocalDisplayHistoryPosition.
    private static func orderedUniqueStorageRows(_ rows: [LocalDisplayHistorySpanRow]) -> Bool {
        guard rows.allSatisfy({ !$0.position.id.isEmpty }),
              Set(rows.map(\.position.id)).count == rows.count else { return false }
        return zip(rows, rows.dropFirst()).allSatisfy { pair in
            let (a, b) = (pair.0.position, pair.1.position)
            return a.createdAt < b.createdAt || (a.createdAt == b.createdAt && a.rowID < b.rowID)
        }
    }

    /// - Input: two persisted storage positions.
    /// - Output: exact byte identity and tuple equality.
    /// - What: avoids text normalization or position approximation.
    /// - Dependencies: exact.
    private static func positionEqual(_ a: LocalDisplayHistoryPosition, _ b: LocalDisplayHistoryPosition) -> Bool {
        exact(a.id, b.id) && a.createdAt == b.createdAt && a.rowID == b.rowID
    }

    /// - Input: two immutable UTF-8 values.
    /// - Output: byte-exact equality.
    /// - What: canonical Unicode equivalence cannot stand in for row identity.
    /// - Dependencies: String.UTF8View.
    private static func exact(_ a: String, _ b: String) -> Bool {
        a.utf8.elementsEqual(b.utf8)
    }

    /// - Input: actual canonical MessageRole.
    /// - Output: exact database role spelling.
    /// - What: unknown persisted roles cannot become user anchors.
    /// - Dependencies: MessageRole.
    private static func roleName(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }
}
