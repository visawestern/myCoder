import Foundation

extension OrdinaryWireHistory {
    package struct ProjectedHistory: Sendable {
        package let entries: [Entry]
        package let leadingMessageCount: Int
        package let priorGroups: [OrdinaryEstimatedCompactionFallback.Group]

        fileprivate init(entries: [Entry], leadingMessageCount: Int,
                         priorGroups: [OrdinaryEstimatedCompactionFallback.Group]) {
            self.entries = entries
            self.leadingMessageCount = leadingMessageCount
            self.priorGroups = priorGroups
        }
    }

    /// - Input: complete owner-bound history, current user, and immutable harness.
    /// - Output: the same full chronology with actual emitted-range descriptors.
    /// - What: computes descriptors as part of projection, never from captions or role guesses.
    ///   A recorded turn is indivisible; a legacy group may be compacted only when it is
    ///   an ordinary authored user/complete assistant pair with no ambiguous stored evidence.
    /// - Dependencies: ordinary projection guards, typed ledger events, bounded policy groups.
    package static func projectWithLayout(
        _ prior: [Item], currentUser: CurrentUser, systemPrompt: String?, dialect: Dialect
    ) throws -> ProjectedHistory {
        let session = try byteKey(currentUser.sessionID)
        var seen: Set<Data> = [try byteKey(currentUser.rowID)]
        var out = [Entry]()
        if let systemPrompt, !systemPrompt.isEmpty {
            out.append(.init(message: Content(systemPrompt).message("system"), provenance: .harness))
        }
        let leading = out.count
        var groups = [OrdinaryEstimatedCompactionFallback.Group]()
        var legacy: LegacyGroup?
        for item in prior {
            switch item {
            case .recorded(let turn):
                try admit(turn.owner.sessionID, rows: [turn.owner.userID, turn.owner.assistantID],
                          session: session, seen: &seen)
                finishLegacy(&legacy, into: &groups)
                let start = out.count
                try projectTurn(turn, dialect: dialect, into: &out)
                groups.append(.init(id: Data(turn.owner.userID.utf8), messageCount: out.count - start,
                                    state: completeForCompaction(turn) ? .completed : .protected))
            case .historical(let row):
                try admit(row.sessionID, rows: [row.rowID], session: session, seen: &seen)
                if row.role == .user { finishLegacy(&legacy, into: &groups) }
                if legacy == nil {
                    legacy = LegacyGroup(id: Data(row.rowID.utf8), startsWithUser: row.role == .user)
                }
                let start = out.count
                try projectHistorical(row, into: &out)
                legacy?.add(row, messageCount: out.count - start)
            }
        }
        finishLegacy(&legacy, into: &groups)
        out.append(.init(message: currentUser.content.message("user"), provenance: .human))
        return .init(entries: out, leadingMessageCount: leading, priorGroups: groups)
    }

    private struct LegacyGroup {
        let id: Data
        let startsWithUser: Bool
        var messageCount = 0
        var assistantRows = 0
        var protected = false

        /// - Input: One historical row and exact number of projected messages.
        /// - Output: Updated indivisible group descriptor.
        /// - What: Protect unknown, interrupted or incomplete history.
        /// - Dependencies: HistoricalRow and typed pieces.
        mutating func add(_ row: HistoricalRow, messageCount: Int) {
            self.messageCount += messageCount
            if row.role == .assistant { assistantRows += 1 }
            if row.role == .system || row.wasInterrupted || row.pieces.isEmpty || messageCount == 0 {
                protected = true
            }
            for piece in row.pieces {
                // Unknown tool/renderer/old summary evidence cannot be certified
                // as an exactly resolved logical round.
                if case .content = piece { continue }
                protected = true
            }
        }

        var descriptor: OrdinaryEstimatedCompactionFallback.Group {
            .init(id: id, messageCount: messageCount,
                  state: startsWithUser && assistantRows == 1 && !protected ? .completed : .protected)
        }
    }

    /// - Input: Pending legacy group and accumulated descriptors.
    /// - Output: Append the descriptor once; reset pending group.
    /// - What: Retain chronology and avoid split boundary.
    /// - Dependencies: LegacyGroup.
    private static func finishLegacy(_ pending: inout LegacyGroup?,
                                     into groups: inout [OrdinaryEstimatedCompactionFallback.Group]) {
        if let pendingValue = pending { groups.append(pendingValue.descriptor) }
        pending = nil
    }

    /// - Input: validated native/text ledger with original logical completion.
    /// - Output: true only for a terminal answer with no unposted/unresolved outcomes.
    /// - What: archive appearance or a finished DB row alone is not proof of readiness.
    /// - Dependencies: captured event states and byte-exact call IDs.
    private static func completeForCompaction(_ turn: Turn) -> Bool {
        guard turn.state == .completed, let last = turn.events.last,
              case .assistant = last.event else { return false }
        for event in turn.events {
            switch event.event {
            case .native(let batch):
                let calls = Set(batch.calls.map { Data($0.id.utf8) })
                let results = Set(batch.results.map { Data($0.callID.utf8) })
                guard batch.wireWasAppended, !calls.isEmpty, calls == results,
                      batch.results.allSatisfy({ completeResultKind($0.kind) && $0.wireText != nil })
                else { return false }
            case .emulated(let batch):
                guard batch.postedFeedback != nil, !batch.observations.isEmpty,
                      batch.observations.allSatisfy({
                          $0.resultKind.map(completeResultKind) == true && $0.recordedResult != nil
                      })
                else { return false }
            case .user, .assistant, .host: break
            }
        }
        return true
    }

    /// - Input: Exact typed logical result kind.
    /// - Output: True only for resolved result kinds eligible for compaction.
    /// - What: Never compact cancelled or unresolved native results.
    /// - Dependencies: ResultKind.
    private static func completeResultKind(_ kind: ResultKind) -> Bool {
        switch kind {
        case .observed, .denied, .cachedReplay, .repeatBlocked: true
        case .cancelled, .unresolved: false
        }
    }
}
