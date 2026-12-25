import Foundation
import SwiftUI
import MyCoderCore
import MyCoderServices

/// One scene's ordinary sidebar-selection to first visible native prose draw.
/// No observable UI state, message text, logging, storage or renderer policy.
@MainActor
package final class PassiveVisibleProseOpeningTiming {
    package enum Status: Equatable, Sendable {
        case idle, awaitingProse, recorded, cancelled, timedOut, unverifiedDraw
    }

    package struct Snapshot: Equatable, Sendable {
        package let attempts: Int
        package let samples: Int
        package let status: Status
        package let lastSuccessfulElapsed: Duration?
    }

    package struct Ticket: Equatable, Sendable {
        package let intentID: UUID
        package let owner: ChatTurnDisplayPolicy.Owner
        package let projectRoot: String

        /// - Input: two immutable opening bindings.
        /// - Output: exact scene, visit, chat and root equality.
        /// - What: no canonical-equivalent Unicode identities are accepted.
        /// - Dependencies: owner and UTF-8 equality.
        package static func == (lhs: Ticket, rhs: Ticket) -> Bool {
            lhs.intentID == rhs.intentID && lhs.owner == rhs.owner
                && lhs.owner.chatID.utf8.elementsEqual(rhs.owner.chatID.utf8)
                && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
        }
    }

    package struct RowTicket: Equatable, Sendable {
        package let opening: Ticket
        package let display: ChatTurnDisplayPolicy.Owner?
        package let displayProjectRoot: String?
        package let messageID: String
    }

    private struct Pending {
        let id: UUID
        let chatID: String
        let began: ContinuousClock.Instant
        var ticket: Ticket?
        var actualDisplay: ChatTurnDisplayPolicy.Owner?
    }

    package let isEnabled: Bool
    private var pending: Pending?
    private var attempts = 0
    private var samples = 0
    private var status: Status = .idle
    private var lastSuccessfulElapsed: Duration?
    private static let timeout: Duration = .seconds(30)
    package var hasPendingIntent: Bool { pending != nil }

    package init(enabled: Bool = false) { isEnabled = enabled }

    /// - Input: actual sidebar selection's target and monotonic instant.
    /// - Output: one reservation, replacing any previous unsampled intent.
    /// - What: only metadata, at most one outstanding measurement.
    /// - Dependencies: ContinuousClock and exact session identity.
    @discardableResult
    package func begin(chatID: String, now: ContinuousClock.Instant = ContinuousClock().now) -> UUID? {
        guard isEnabled, !chatID.isEmpty else { return nil }
        let id = UUID()
        pending = .init(id: id, chatID: chatID, began: now)
        attempts += 1
        status = .awaitingProse
        return id
    }

    /// - Input: same ordinary feed's exact owner and root, sampled before native draw.
    /// - Output: one immutable ticket; nil for old frames, mismatches or timeout.
    /// - What: bind once to the actual selected chat display, never rebind a visit.
    /// - Dependencies: scene owner, project root and monotonic clock.
    package func bind(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String,
                      now: ContinuousClock.Instant = ContinuousClock().now) -> Ticket? {
        expire(now: now)
        guard var current = pending, current.chatID.utf8.elementsEqual(owner.chatID.utf8) else { return nil }
        let ticket = Ticket(intentID: current.id, owner: owner, projectRoot: projectRoot)
        if let bound = current.ticket {
            guard bound == ticket else {
                cancel(intentID: current.id)
                return nil
            }
            return bound
        }
        current.ticket = ticket
        pending = current
        return ticket
    }

    /// - Input: current selected chat after ordinary selection changes.
    /// - Output: none; mismatching pending selection ends without a sample.
    /// - What: prevent previous tickets from surviving A→B→A.
    /// - Dependencies: exact chat bytes.
    package func cancelUnlessTarget(_ chatID: String?) {
        guard let pending else { return }
        guard let chatID, pending.chatID.utf8.elementsEqual(chatID.utf8) else {
            cancel(intentID: pending.id)
            return
        }
    }

    /// - Input: optional exact reservation; nil means current scene's pending intent.
    /// - Output: none; cancel only the matching outstanding measurement.
    /// - What: no stale callback may cancel a newer request.
    /// - Dependencies: pending UUID.
    package func cancel(intentID: UUID? = nil) {
        guard let pending, intentID == nil || pending.id == intentID else { return }
        self.pending = nil
        status = .cancelled
    }

    /// - Input: renderer's exact row ticket and current monotonic time.
    /// - Output: whether this one draw can still contribute.
    /// - What: no glyph/layout work after success, cancellation or timeout.
    /// - Dependencies: same bound owner and row identity.
    package func accepts(_ row: RowTicket, now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        expire(now: now)
        guard !row.messageID.isEmpty, var current = pending, current.ticket == row.opening else { return false }
        // An early draw before the actual display owner is ready may only
        // invalidate the measurement, never become a successful sample.
        guard let display = row.display, let root = row.displayProjectRoot else { return true }
        guard display.windowID == row.opening.owner.windowID,
              display.chatID.utf8.elementsEqual(row.opening.owner.chatID.utf8),
              root.utf8.elementsEqual(row.opening.projectRoot.utf8) else { return true }
        if let bound = current.actualDisplay {
            guard bound == display, bound.chatID.utf8.elementsEqual(display.chatID.utf8) else {
                cancel(intentID: current.id)
                return false
            }
        } else {
            current.actualDisplay = display
            pending = current
        }
        return true
    }

    /// - Input: actual successful native visible-prose draw and its ticket.
    /// - Output: true once, recording only elapsed time and count.
    /// - What: old rows, pooled reuse, repeat draw and timeout cannot sample twice.
    /// - Dependencies: exact ticket, ContinuousClock.
    @discardableResult
    package func recordVisibleProse(_ row: RowTicket, now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard accepts(row, now: now), let pending, now >= pending.began else { return false }
        guard let actual = pending.actualDisplay, let display = row.display, let root = row.displayProjectRoot,
              actual == display, actual.chatID.utf8.elementsEqual(display.chatID.utf8),
              display.windowID == row.opening.owner.windowID,
              display.chatID.utf8.elementsEqual(row.opening.owner.chatID.utf8),
              root.utf8.elementsEqual(row.opening.projectRoot.utf8) else {
            self.pending = nil
            status = .unverifiedDraw
            return false
        }
        lastSuccessfulElapsed = pending.began.duration(to: now)
        samples += 1
        self.pending = nil
        status = .recorded
        return true
    }

    /// - Input: monotonic current time.
    /// - Output: public content-free aggregate for this window's diagnostics.
    /// - What: no persisted session IDs, paths, text or per-frame events.
    /// - Dependencies: status, counts, bounded last measurement.
    package func snapshot(now: ContinuousClock.Instant = ContinuousClock().now) -> Snapshot {
        expire(now: now)
        return .init(attempts: attempts, samples: samples, status: status,
                     lastSuccessfulElapsed: lastSuccessfulElapsed)
    }

    /// - Input: monotonic instant. - Output: none.
    /// - What: expire lazily; no timer, task, or polling. - Dependencies: timeout.
    private func expire(now: ContinuousClock.Instant) {
        guard let pending, pending.began.duration(to: now) >= Self.timeout else { return }
        self.pending = nil
        status = .timedOut
    }
}

private struct PassiveVisibleProseRowTicketKey: EnvironmentKey {
    static let defaultValue: PassiveVisibleProseOpeningTiming.RowTicket? = nil
}
extension EnvironmentValues {
    package var passiveVisibleProseRowTicket: PassiveVisibleProseOpeningTiming.RowTicket? {
        get { self[PassiveVisibleProseRowTicketKey.self] }
        set { self[PassiveVisibleProseRowTicketKey.self] = newValue }
    }
}

/// Explicit isolated fixture timing only. An ordinary app's existing UI
/// services remain the authoritative timer whenever they are present.
private struct PassiveVisibleProseFixtureTimingKey: EnvironmentKey {
    static let defaultValue: PassiveVisibleProseOpeningTiming? = nil
}
extension EnvironmentValues {
    package var passiveVisibleProseFixtureTiming: PassiveVisibleProseOpeningTiming? {
        get { self[PassiveVisibleProseFixtureTimingKey.self] }
        set { self[PassiveVisibleProseFixtureTimingKey.self] = newValue }
    }
}

extension AppState {
    /// - Input: exact sidebar button's existing ChatSession.
    /// - Output: original selection action unchanged.
    /// - What: optional scene-local timing starts before selection validation;
    ///   failed selection or an unchanged selection records no first draw.
    /// - Dependencies: existing selectSession and scene UI services.
    package func selectSessionMeasuringVisibleProse(_ session: ChatSession) {
        let timing = uiServices.visibleProseOpeningTiming
        guard timing.isEnabled else {
            selectSession(session)
            return
        }
        let alreadySelected = selectedSession?.id.utf8.elementsEqual(session.id.utf8) == true
        let intentID = alreadySelected ? nil : timing.begin(chatID: session.id)
        selectSession(session)
        if let intentID, selectedSession?.id.utf8.elementsEqual(session.id.utf8) != true {
            timing.cancel(intentID: intentID)
        }
    }
}
