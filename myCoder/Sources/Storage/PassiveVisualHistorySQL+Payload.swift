import SQLite

extension PassiveVisualHistorySQL {
    /// - Input: selected in-range page metadata, direction and logical start.
    /// - Output: exact bounded stored rows and adjacent issued cursors.
    /// - What: retain every validated logical ID; load only an admitted subset
    ///   of visible fallback/text bytes, with an explicit omitted-payload state.
    /// - Dependencies: payloadBudget, readPayloads, exact interval identity.
    static func materialize(_ connection: Connection, interval: PassiveVisualHistoryInterval,
                            metadata: [Metadata], startIndex: Int, direction: PassiveVisualHistoryPageDirection,
                            includePreviewText: Bool = true) throws -> PassiveVisualHistoryStoredPage? {
        let selected = includePreviewText ? payloadBudget(metadata, direction: direction) : []
        guard let payloads = try readPayloads(connection, sessionID: interval.sessionID, selected: selected)
        else { return nil }
        let rows = metadata.enumerated().map { offset, row in
            let payload = payloads[row.position.rowID]
            let receipt = PassiveVisualHistoryRowReceipt(position: row.position, index: startIndex + offset,
                intervalID: interval.intervalID,
                allowsIndividualRead: includePreviewText && payload == nil && individuallyReadable(row))
            return storedRow(row, receipt: receipt, payload: payload)
        }
        let older = rows.first.flatMap { row -> PassiveVisualHistoryCursor? in
            guard row.index > 0 else { return nil }
            return .init(position: row.position, index: row.index, intervalID: interval.intervalID)
        }
        let newer = rows.last.flatMap { row -> PassiveVisualHistoryCursor? in
            guard row.index < interval.rowCount - 1 else { return nil }
            return .init(position: row.position, index: row.index, intervalID: interval.intervalID)
        }
        return .init(rows: rows, olderCursor: older, newerCursor: newer)
    }

    /// - Input: one exact, previously aggregate-omitted row and issued receipt.
    /// - Output: a single independently bounded stored row, retaining that identity.
    /// - What: repeat the whole single-row preflight before preparing body queries;
    ///   never recover oversized/malformed text or any hidden part payload.
    /// - Dependencies: individuallyReadable, readPayloads and storedRow.
    static func materializeRow(_ connection: Connection, interval: PassiveVisualHistoryInterval,
                               metadata: Metadata, receipt: PassiveVisualHistoryRowReceipt)
        throws -> PassiveVisualHistoryStoredRow? {
        guard receipt.intervalID == interval.intervalID, receipt.allowsIndividualRead,
              exactPosition(metadata.position, receipt.position), individuallyReadable(metadata),
              let payloads = try readPayloads(connection, sessionID: interval.sessionID, selected: [metadata]),
              let payload = payloads[metadata.position.rowID] else { return nil }
        return storedRow(metadata, receipt: receipt, payload: payload)
    }

    /// - Input: exact selected row metadata, immutable receipt and optional admitted prose.
    /// - Output: ordered stored row with honest payload completeness and eligibility.
    /// - What: only an actual omitted independently readable row advertises recovery;
    ///   an individually read row keeps its receipt but no longer advertises recovery.
    /// - Dependencies: selected read payload and persisted flags.
    private static func storedRow(_ row: Metadata, receipt: PassiveVisualHistoryRowReceipt,
                                  payload: Payload?) -> PassiveVisualHistoryStoredRow {
        .init(index: receipt.index, position: row.position,
            role: row.role, finished: row.finished, streaming: row.streaming, hasMetadata: row.hasMetadata,
            needsMaterialization: payload == nil || row.hasReasoning || row.hasMetadata || row.hasOtherParts
                || row.streaming || !row.finished || row.role == "system",
            receipt: receipt, canReadVisibleTextIndividually: payload == nil && receipt.allowsIndividualRead,
            fallback: payload?.fallback, textParts: payload?.texts ?? [])
    }

    /// - Input: one row's validated preflight metadata.
    /// - Output: true only for nonempty visible payload within both independent hard limits.
    /// - What: do not offer a recovery read that cannot fit even on its own;
    ///   hidden parts/status remain omitted even if some ordinary prose fits.
    /// - Dependencies: metadata byte and part counts.
    private static func individuallyReadable(_ row: Metadata) -> Bool {
        row.badTextCount == 0 && row.fallbackBytes <= byteBudget
            && row.textBytes <= byteBudget - row.fallbackBytes && row.textCount <= partBudget
            && (row.fallbackBytes > 0 || row.textBytes > 0)
    }

    /// - Input: metadata for at most one 60-row viewport.
    /// - Output: a subset admitted before the body SELECT is even prepared.
    /// - What: prefer rows nearest the requested edge; cap aggregate fallback
    ///   plus text bytes at 512 KiB and text part count at 512. Oversize rows
    ///   keep their positions/status but no payload, never an abbreviated body.
    /// - Dependencies: preflight byte/part counts from the same read snapshot.
    private static func payloadBudget(_ rows: [Metadata],
                                      direction: PassiveVisualHistoryPageDirection) -> [Metadata] {
        let ordered = direction == .older ? Array(rows.reversed()) : rows
        var remainingBytes = byteBudget
        var remainingParts = partBudget
        var accepted: [Metadata] = []
        for row in ordered {
            guard row.badTextCount == 0, row.fallbackBytes <= remainingBytes,
                  row.textBytes <= remainingBytes - row.fallbackBytes,
                  row.textCount <= remainingParts else { continue }
            remainingBytes -= row.fallbackBytes + row.textBytes
            remainingParts -= row.textCount
            accepted.append(row)
        }
        return accepted
    }

    /// - Input: the already budget-admitted exact selected keys.
    /// - Output: only those rows' valid fallback and ordered text payload.
    /// - What: two bounded queries; no hidden part type, metadata, reasoning,
    ///   tool argument/result or raw response columns are selected.
    /// - Dependencies: indexed rowid lookup and text-only part query.
    private static func readPayloads(_ connection: Connection, sessionID: String, selected: [Metadata])
        throws -> [Int64: Payload]? {
        guard !selected.isEmpty else { return [:] }
        let placeholders = selected.map { _ in "?" }.joined(separator: ",")
        var bindings: [Binding?] = []
        for row in selected { bindings.append(row.position.rowID) }
        bindings.append(sessionID)
        let fallbackRows = try SQLiteSafeQuery.rows(try connection.prepare("""
            SELECT rowid, CAST(content AS BLOB) FROM messages
            WHERE rowid IN (\(placeholders)) AND session_id = ? COLLATE BINARY
            """, bindings))
        var expected: [Int64: Metadata] = [:]
        for row in selected { expected[row.position.rowID] = row }
        guard var result = decodeFallbacks(fallbackRows, expected: expected) else { return nil }
        let partCount = selected.reduce(Int64(0)) { $0 + $1.textCount }
        if partCount > 0 {
            bindings.append(partCount + 1)
            let partRows = try SQLiteSafeQuery.rows(try connection.prepare("""
                SELECT m.rowid, CAST(p.content AS BLOB)
                FROM messages m CROSS JOIN message_parts p ON p.message_id = m.id COLLATE BINARY
                WHERE m.rowid IN (\(placeholders)) AND m.session_id = ? COLLATE BINARY
                  AND p.type = 'text' COLLATE BINARY
                ORDER BY m.rowid, p.sequence_order, p.rowid LIMIT ?
                """, bindings))
            guard Int64(partRows.count) == partCount,
                  appendTextParts(partRows, expected: expected, result: &result) else { return nil }
        }
        guard selected.allSatisfy({ row in
            guard let payload = result[row.position.rowID] else { return false }
            return Int64(payload.texts.count) == row.textCount && payload.textBytes == row.textBytes
        }) else { return nil }
        return result
    }

    /// - Input: bounded fallback rows and metadata identity/byte budget.
    /// - Output: exact fallback strings keyed by actual requested rowid.
    /// - What: reject malformed UTF8, missing/duplicate keys and byte mismatch.
    /// - Dependencies: strictText, immutable metadata.
    private static func decodeFallbacks(_ rows: [[Binding?]], expected: [Int64: Metadata]) -> [Int64: Payload]? {
        guard rows.count == expected.count else { return nil }
        var decoded: [Int64: Payload] = [:]
        for row in rows {
            guard row.count == 2, let key = row[0] as? Int64,
                  let metadata = expected[key], decoded[key] == nil,
                  let text = strictText(row[1]), Int64(text.utf8.count) == metadata.fallbackBytes else { return nil }
            decoded[key] = .init(fallback: text)
        }
        return decoded
    }

    /// - Input: bounded ordered text parts and per-row preflight counts.
    /// - Output: true only if every payload belongs to a selected row.
    /// - What: preserve ordering and refuse malformed or excess payload.
    /// - Dependencies: strictText, selected metadata and result.
    private static func appendTextParts(_ rows: [[Binding?]], expected: [Int64: Metadata],
                                        result: inout [Int64: Payload]) -> Bool {
        for row in rows {
            guard row.count == 2, let key = row[0] as? Int64, let metadata = expected[key],
                  var payload = result[key], let text = strictText(row[1]),
                  Int64(payload.texts.count) < metadata.textCount,
                  Int64(text.utf8.count) <= metadata.textBytes - payload.textBytes else { return false }
            payload.texts.append(text)
            payload.textBytes += Int64(text.utf8.count)
            result[key] = payload
        }
        return true
    }
}
