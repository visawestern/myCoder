import Foundation
import MyCoderServices

/// Content-free observation of ONE latest actual owner-local idle attempt.
/// Absence of a claim or release is not evidence of a memory reduction.
package struct PassiveIdleDiagnosticReceipt: Equatable, Sendable {
    package struct ReleaseAttempt: Equatable, Sendable {
        package let before: Int
        package let after: Int
        package let released: Int
    }

    package var armCount = 0
    package var armedGroupCount: Int?
    package var claimedGroupCount: Int?
    package var elapsedAtClaim: Duration?
    package var preparedHiddenRows: Int?
    package var nativeAcknowledged = false
    package var releaseAttempts: [ReleaseAttempt] = []
}

/// One bounded in-memory capture. UUIDs fence concrete events internally;
/// no session IDs, paths, row IDs, bodies, real-time date or log are retained.
struct PassiveIdleDiagnosticCapture {
    private(set) var receipt = PassiveIdleDiagnosticReceipt()
    private var ticketID: UUID?
    private var armedAt: ContinuousClock.Instant?
    private var correctionRevision: UUID?

    /// - Input: actual new scheduled deadline, not a repeated current sample.
    /// - Output: latest numeric observation and original monotonic arm time.
    /// - What: retain only this attempt, counting re-arms without an event list.
    /// - Dependencies: actual deadline policy interval.
    mutating func recordArm(ticketID: UUID, due: ContinuousClock.Instant, groupCount: Int) {
        let nextCount = receipt.armCount + 1
        receipt = PassiveIdleDiagnosticReceipt(armCount: nextCount, armedGroupCount: groupCount)
        self.ticketID = ticketID
        armedAt = due.advanced(by: .zero - ChatTurnDisplayPolicy.renderedCacheIdleInterval)
        correctionRevision = nil
    }

    /// - Input: actual successful one-shot deadline consumption.
    /// - Output: group count and elapsed monotonic duration for the same ticket.
    /// - What: ignore unrelated, old or duplicate claims; no inferred eligibility.
    /// - Dependencies: original arm and actual caller claim.
    mutating func recordClaim(ticketID: UUID, now: ContinuousClock.Instant, groupCount: Int) {
        guard self.ticketID == ticketID, let armedAt, receipt.elapsedAtClaim == nil else { return }
        receipt.claimedGroupCount = groupCount
        receipt.elapsedAtClaim = armedAt.duration(to: now)
    }

    /// - Input: actual armed provisional idle trim revision and hidden count.
    /// - Output: numeric candidate only, not an accepted native publication.
    /// - What: correlate this same concrete claimed deadline with later acknowledgement.
    /// - Dependencies: current claim and unique correction revision.
    mutating func recordPrepared(correctionRevision: UUID, hiddenRows: Int) {
        guard receipt.elapsedAtClaim != nil, self.correctionRevision == nil else { return }
        self.correctionRevision = correctionRevision
        receipt.preparedHiddenRows = hiddenRows
    }

    /// - Input: actual successful native idle correction acknowledgement.
    /// - Output: accepted publication observed for this same correction.
    /// - What: does not assume any native layout was detached or released yet.
    /// - Dependencies: concrete prepared revision and actual caller.
    mutating func recordAcknowledged(correctionRevision: UUID) {
        guard self.correctionRevision == correctionRevision else { return }
        receipt.nativeAcknowledged = true
    }

    /// - Input: current exact release correction revision.
    /// - Output: whether opt-in detached counts can be collected now.
    /// - What: no additional work outside at most the two actual permitted releases.
    /// - Dependencies: current acknowledgment and bounded attempts.
    func wantsPoolCounts(correctionRevision: UUID) -> Bool {
        self.correctionRevision == correctionRevision && receipt.nativeAcknowledged && receipt.releaseAttempts.count < 2
    }

    /// - Input: actual exact pool counts immediately around the scoped release.
    /// - Output: next bounded numeric attempt; no process-memory estimate.
    /// - What: records observed counts, including zero, without altering release authority.
    /// - Dependencies: acknowledged correction and existing pool accounting.
    mutating func recordRelease(correctionRevision: UUID, before: Int, after: Int, released: Int) {
        guard wantsPoolCounts(correctionRevision: correctionRevision) else { return }
        receipt.releaseAttempts.append(.init(before: before, after: after, released: released))
    }
}

extension PassiveStructuralPanelRuntime {
    /// - Input: explicit local QA opt-in for an already mounted owner.
    /// - Output: true only when this runtime has a current scope.
    /// - What: default off; owner/source changes discard this capture automatically.
    /// - Dependencies: current local scope; no global preference or account.
    @discardableResult
    package func beginIdleDiagnosticCapture() -> Bool {
        guard scope != nil else { return false }
        idleDiagnosticCapture = .init()
        return true
    }

    package var idleDiagnosticReceipt: PassiveIdleDiagnosticReceipt? { idleDiagnosticCapture?.receipt }

    /// - Input: the current local diagnostic capture, if enabled.
    /// - Output: content-free value and no retained capture.
    /// - What: explicit stop/read, with no file or network output.
    /// - Dependencies: local optional capture.
    @discardableResult
    package func endIdleDiagnosticCapture() -> PassiveIdleDiagnosticReceipt? {
        defer { idleDiagnosticCapture = nil }
        return idleDiagnosticReceipt
    }
}
