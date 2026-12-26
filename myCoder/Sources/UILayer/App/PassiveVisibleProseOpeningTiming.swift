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

    /// The button captures its own live primary native visit at presentation.
    /// The diagnostic must not keep that window or its panel alive.
    @MainActor
    package final class SceneReceipt {
        private weak var panel: WorkspacePanelVisibilityPresentation?
        private let sceneID: UUID
        private let nativeVisit: UUID

        /// - Input: the presented button's exact scene and native panel.
        /// - Output: a weak receipt only for a currently live primary.
        /// - What: never borrow another window or a later presentation.
        /// - Dependencies: scene identity and the live native visit.
        package init?(sceneID: UUID?, panel: WorkspacePanelVisibilityPresentation?) {
            guard let sceneID, let panel, panel.ownerID == sceneID, panel.isPrimaryBacked,
                  let nativeVisit = panel.livePresentationID else { return nil }
            self.sceneID = sceneID
            self.panel = panel
            self.nativeVisit = nativeVisit
        }

        fileprivate var isLive: Bool {
            guard let panel else { return false }
            return panel.isPrimaryBacked && panel.livePresentationID == nativeVisit
        }

        /// - Input: the caller's scene and panel. - Output: exact attribution.
        /// - What: same UUID alone is insufficient. - Dependencies: object identity.
        fileprivate func owns(sceneID: UUID?, panel: WorkspacePanelVisibilityPresentation?) -> Bool {
            guard let own = self.panel else { return false }
            return own === panel && self.sceneID == sceneID
        }
    }

    package struct BackendTarget: Equatable {
        package let chatID: String
        package let projectRoot: String
        package let visit: WorkspaceSceneBackendVisit

        /// - Input: current and confirmed target. - Output: exact live visit equality.
        /// - What: reject chat/project ABA and byte-distinct aliases.
        /// - Dependencies: existing selection epochs and UTF-8.
        package static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.visit == rhs.visit && lhs.chatID.utf8.elementsEqual(rhs.chatID.utf8)
                && lhs.projectRoot.utf8.elementsEqual(rhs.projectRoot.utf8)
        }
    }

    private struct Pending {
        let id: UUID
        let chatID: String
        let began: ContinuousClock.Instant
        let scene: SceneReceipt
        let currentBackend: @MainActor () -> BackendTarget?
        var backend: BackendTarget?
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

    /// - Input: presented primary visit, exact sidebar target and monotonic instant.
    /// - Output: one reservation before selection; it cannot bind until confirmed.
    /// - What: only metadata, at most one outstanding measurement.
    /// - Dependencies: SceneReceipt, weak current-backend reader and ContinuousClock.
    @discardableResult
    package func begin(chatID: String, scene: SceneReceipt?,
                       currentBackend: @escaping @MainActor () -> BackendTarget?,
                       now: ContinuousClock.Instant = ContinuousClock().now) -> UUID? {
        guard isEnabled, !chatID.isEmpty, let scene, scene.isLive else { return nil }
        let id = UUID()
        pending = .init(id: id, chatID: chatID, began: now, scene: scene, currentBackend: currentBackend)
        attempts += 1
        status = .awaitingProse
        return id
    }

    /// - Input: the original selection's successful completion, identified by nonce.
    /// - Output: exact post-selection backend visit for the pending intent.
    /// - What: a reentrant, stale, failed or superseded selection cannot seal it.
    /// - Dependencies: original selection receipt and live native scene.
    package func confirmSelection(intentID: UUID) {
        guard var current = pending, current.id == intentID, current.backend == nil else { return }
        guard current.scene.isLive, let backend = current.currentBackend(),
              current.chatID.utf8.elementsEqual(backend.chatID.utf8) else {
            cancel(intentID: current.id)
            return
        }
        current.backend = backend
        pending = current
    }

    /// - Input: the returned original selection's nonce. - Output: no failed reservation.
    /// - What: only clean up if the completion callback did not seal this exact intent.
    /// - Dependencies: exact pending nonce and confirmed backend target.
    package func cancelUnconfirmed(intentID: UUID) {
        guard pending?.backend == nil else { return }
        cancel(intentID: intentID)
    }

    /// - Input: actual feed owner, exact native panel and project root before native draw.
    /// - Output: one immutable ticket; nil for peers, mismatches or timeout.
    /// - What: peers never change pending state; the initiating feed never rebinds a visit.
    /// - Dependencies: exact scene, live backend and monotonic clock.
    package func bind(owner: ChatTurnDisplayPolicy.Owner, projectRoot: String,
                      panel: WorkspacePanelVisibilityPresentation?,
                      now: ContinuousClock.Instant = ContinuousClock().now) -> Ticket? {
        guard let pending, pending.scene.owns(sceneID: owner.windowID, panel: panel) else { return nil }
        expire(now: now)
        guard var current = self.pending, confirmedAndLive(current),
              current.chatID.utf8.elementsEqual(owner.chatID.utf8) else { return nil }
        let ticket = Ticket(intentID: current.id, owner: owner, projectRoot: projectRoot)
        if let bound = current.ticket {
            guard bound == ticket else {
                cancel(intentID: current.id)
                return nil
            }
            return bound
        }
        guard let backend = current.backend,
              backend.projectRoot.utf8.elementsEqual(projectRoot.utf8) else { return nil }
        current.ticket = ticket
        self.pending = current
        return ticket
    }

    /// - Input: the lifecycle caller's actual scene and native panel.
    /// - Output: no change for foreign callbacks; invalidate an obsolete own selection.
    /// - What: verify live state, not a possibly delayed reported chat ID.
    /// - Dependencies: exact caller and current confirmed backend visit.
    package func cancelIfSelectionChanged(sceneID: UUID?, panel: WorkspacePanelVisibilityPresentation?) {
        guard let current = pending, current.scene.owns(sceneID: sceneID, panel: panel) else { return }
        _ = confirmedAndLive(current)
    }

    /// - Input: exact reservation nonce. - Output: none; retire only that measurement.
    /// - What: no stale callback may cancel a newer request. - Dependencies: pending UUID.
    package func cancel(intentID: UUID) {
        guard pending?.id == intentID else { return }
        self.pending = nil
        status = .cancelled
    }

    /// - Input: one pending reservation. - Output: whether it is sealed and still live.
    /// - What: an early same-scene render waits; a departed or superseded visit retires.
    /// - Dependencies: exact native mount and backend visit.
    private func confirmedAndLive(_ current: Pending) -> Bool {
        guard current.scene.isLive else {
            cancel(intentID: current.id)
            return false
        }
        guard let backend = current.backend else { return false }
        guard current.currentBackend() == backend else {
            cancel(intentID: current.id)
            return false
        }
        return true
    }

    /// - Input: renderer's exact row ticket and current monotonic time.
    /// - Output: whether this one draw can still contribute.
    /// - What: no glyph/layout work after success, cancellation or timeout.
    /// - Dependencies: same bound owner and row identity.
    package func accepts(_ row: RowTicket, now: ContinuousClock.Instant = ContinuousClock().now) -> Bool {
        guard !row.messageID.isEmpty, pending?.ticket == row.opening else { return false }
        expire(now: now)
        guard var current = pending, confirmedAndLive(current) else { return false }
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
    /// - Input: existing sidebar chat and its original, optional primary visit.
    /// - Output: the same selection action, with or without a diagnostic.
    /// - What: reserve before selection; only its exact successful completion seals.
    /// - Dependencies: existing selectSession and scene UI services.
    package func selectSessionMeasuringVisibleProse(_ session: ChatSession,
        scene: PassiveVisibleProseOpeningTiming.SceneReceipt?) {
        let timing = uiServices.visibleProseOpeningTiming
        guard timing.isEnabled, selectedSessionID?.utf8.elementsEqual(session.id.utf8) != true,
              let intentID = timing.begin(chatID: session.id, scene: scene,
                currentBackend: { [weak self] in self?.visibleProseBackendTarget }) else {
            selectSession(session)
            return
        }
        defer { timing.cancelUnconfirmed(intentID: intentID) }
        selectSession(session, afterStableSelection: { timing.confirmSelection(intentID: intentID) })
    }

    private var visibleProseBackendTarget: PassiveVisibleProseOpeningTiming.BackendTarget? {
        guard let chatID = selectedSessionID else { return nil }
        return .init(chatID: chatID, projectRoot: toolWorkingDirectory, visit: workspaceSceneBackendVisit)
    }
}
