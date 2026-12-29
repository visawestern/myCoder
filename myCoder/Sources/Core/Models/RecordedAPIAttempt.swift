import Foundation

/// One locally observed HTTP dispatch. Its identifier is generated on this
/// device, never copied from a provider, endpoint, payload or response header.
package struct RecordedAPIAttempt: Codable, Hashable, Identifiable, Sendable {
    package enum Kind: String, Codable, Sendable { case stream, completion }
    package enum Outcome: String, Codable, Sendable { case response, interrupted, failed }

    /// Only explicitly reported numbers from a single unambiguous usage event.
    /// Multiple reports on the same request must never be summed.
    package struct Report: Codable, Hashable, Sendable {
        package let eventNumber: Int
        package let promptTokens: Int?
        package let cacheReadTokens: Int?
        package let costUSD: Double?

        /// - Input: one raw event and its one-based position in this response.
        /// - Output: redaction-safe numeric report, or nil.
        /// - What: reuse the strict wire reader, discarding even the remote ID.
        /// - Dependencies: CapturedProviderCacheUsageReader.
        package init?(event: String, eventNumber: Int) {
            guard eventNumber > 0,
                  let usage = CapturedProviderCacheUsageReader.recentReports(events: [event]).first?.usage else { return nil }
            self.eventNumber = eventNumber
            promptTokens = usage.promptTokens
            cacheReadTokens = usage.cacheReadTokens
            costUSD = usage.costUSD
        }

        fileprivate var valid: Bool {
            let allowed = 0...9_007_199_254_740_991
            guard eventNumber > 0, promptTokens != nil || cacheReadTokens != nil || costUSD != nil,
                  UsageCostSafety.sanitized(costUSD) == costUSD,
                  [promptTokens, cacheReadTokens].compactMap({ $0 }).allSatisfy(allowed.contains) else { return false }
            if let promptTokens, let cacheReadTokens, cacheReadTokens > promptTokens { return false }
            return true
        }
    }

    package static let historyLimit = 16
    package static let reportLimit = 8
    package let id: UUID
    package let ordinal: Int
    package let kind: Kind
    package let startedAt: Date
    package let finishedAt: Date
    package let outcome: Outcome
    package let reports: [Report]

    /// - Input: dispatch facts, local order and recent reports for this attempt alone.
    /// - Output: bounded evidence with a new local identity.
    /// - What: retain a short tail without assuming a provider emitted one final total.
    /// - Dependencies: Date, UUID and Report.
    package init(ordinal: Int, kind: Kind, startedAt: Date, finishedAt: Date, outcome: Outcome, reports: [Report],
                 id: UUID = UUID()) {
        self.id = id
        self.ordinal = ordinal
        self.kind = kind
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.reports = Array(reports.suffix(Self.reportLimit))
    }

    /// - Input: API evidence for exactly one observed local preparation.
    /// - Output: true for bounded and strictly ordered observations only.
    /// - What: reject implausible dates, malformed numbers and duplicate IDs on restore.
    /// - Dependencies: the same UTC range as RecordedLocalPreparationAttempt.
    static func valid(_ entries: [Self]) -> Bool {
        let utc = -62_135_596_800.0...253_402_300_799.0
        guard (1...historyLimit).contains(entries.count), Set(entries.map(\.id)).count == entries.count,
              zip(entries, entries.dropFirst()).allSatisfy({ $0.ordinal < $1.ordinal }) else { return false }
        return entries.allSatisfy { attempt in
            attempt.ordinal > 0 && attempt.ordinal < Int.max
                && utc.contains(attempt.startedAt.timeIntervalSince1970)
                && utc.contains(attempt.finishedAt.timeIntervalSince1970)
                && attempt.startedAt <= attempt.finishedAt
                && attempt.reports.count <= reportLimit && attempt.reports.allSatisfy(\.valid)
                && zip(attempt.reports, attempt.reports.dropFirst()).allSatisfy { $0.eventNumber < $1.eventNumber }
        }
    }
}
