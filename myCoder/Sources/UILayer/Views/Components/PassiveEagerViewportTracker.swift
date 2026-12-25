import AppKit
import Foundation
import MyCoderServices

/// Exact scalar native geometry, shared only by the local passive controller.
struct PassiveEagerNativeGeometry: Equatable {
    let markerOriginX: CGFloat
    let markerOriginY: CGFloat
    let markerSize: CGSize
    let visibleX: CGFloat
    let offsetY: CGFloat
    let viewport: CGSize
    let maxOffsetY: CGFloat
    let scale: CGFloat
    var pixel: CGFloat { 1 / scale }
    var atBottom: Bool {
        ChatScrollLogic.isAtPhysicalBottom(offsetY: offsetY, maxOffsetY: maxOffsetY, backingScale: scale)
    }

    /// - Input: another native geometry. - Output: exact layout/calibration equality.
    /// - What: excludes current reader offset. - Dependencies: NativeGeometry.
    func sameLayout(as other: PassiveEagerNativeGeometry) -> Bool {
        markerOriginX == other.markerOriginX && markerOriginY == other.markerOriginY
            && markerSize == other.markerSize && viewport == other.viewport
            && maxOffsetY == other.maxOffsetY && scale == other.scale
    }
}

/// Fresh measured authority; only the same owner, interaction, physical
/// attachment and viewport epoch can authorize a later passive trim.
package struct PassiveEagerViewportReceipt: Equatable, Sendable {
    package let stamp: PassiveEagerRevealAnchorController.Stamp
    package let visibleIDs: Set<String>
    package let isAtPhysicalBottom: Bool
    package let isScrollable: Bool
    package let attachmentID: UUID
    package let interactionID: UUID
    package let viewportEpoch: UInt64
}

package struct PassiveEagerViewportSignal: Sendable {
    let transition: Bool
    let movedAway: Bool
    let isAway: Bool
    let hasSample: Bool

    static let none = Self(transition: false, movedAway: false, isAway: false, hasSample: false)
}

/// A local nonobservable scalar tracker. No row IDs, timers or UI writes
/// are stored per scroll tick; the epoch is a bounded integer.
@MainActor
final class PassiveEagerViewportTracker {
    struct Sample: Equatable {
        let attachmentID: UUID
        let originX: CGFloat
        let originY: CGFloat
        let markerSize: CGSize
        let visibleX: CGFloat
        let offsetY: CGFloat
        let maxOffsetY: CGFloat
        let viewport: CGSize
        let scale: CGFloat
        let atBottom: Bool
    }

    private var previous: Sample?
    private(set) var epoch: UInt64 = 0

    /// - Input: exact current native viewport sample, or nil.
    /// - Output: transition and away-settle hints, not row visibility authority.
    /// - What: changes one epoch only when scalar local geometry changes.
    /// - Dependencies: Sample, PassiveEagerViewportSignal.
    func observe(_ current: Sample?) -> PassiveEagerViewportSignal {
        let old = previous
        guard current != old else {
            return .init(transition: false, movedAway: false, isAway: current?.atBottom == false,
                         hasSample: current != nil)
        }
        previous = current
        epoch &+= 1
        let transition = old?.attachmentID != current?.attachmentID || old?.atBottom != current?.atBottom
        let away = current?.atBottom == false
        return .init(transition: transition, movedAway: away, isAway: away, hasSample: current != nil)
    }
}

/// One wake coordinator per eligible native document marker. Bounds events
/// only update one timestamp and scalar epoch. At most one deferred settle
/// is outstanding, and every delayed callback is exact-attachment fenced.
@MainActor
final class PassiveEagerViewportWake {
    private weak var controller: PassiveEagerRevealAnchorController?
    private weak var window: NSWindow?
    private weak var scroll: NSScrollView?
    private var attachment: UUID?
    private var callback: (() -> Void)?
    private var notificationTokens: [NSObjectProtocol] = []
    private var signalTicket: UUID?
    private var settleTicket: UUID?
    private var lastAwayMotion: ContinuousClock.Instant?
    private var inputSettlePending = false
    private let settleDelay = Duration.milliseconds(120)

    /// - Input: exact current native attachment and optional panel wake callback.
    /// - Output: no value; observes only this local native window and scroll.
    /// - What: replaces owned observers on rebind and records current scalar geometry.
    /// - Dependencies: observe, NotificationCenter, detach.
    func configure(controller: PassiveEagerRevealAnchorController, window: NSWindow,
                   scroll: NSScrollView, token: UUID, callback: (() -> Void)?) {
        guard let callback else {
            detach()
            return
        }
        if self.controller !== controller || self.window !== window || self.scroll !== scroll || attachment != token {
            detach()
            self.controller = controller
            self.window = window
            self.scroll = scroll
            attachment = token
            let center = NotificationCenter.default
            for name in [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                let observer = center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { self?.observe(token: token) }
                }
                notificationTokens.append(observer)
            }
            let closing = center.addObserver(forName: NSWindow.willCloseNotification,
                                             object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.attachment == token else { return }
                    self.controller?.noteNativeWindowClosing(token: token)
                    self.cancelSettle()
                    self.signal(token: token)
                }
            }
            notificationTokens.append(closing)
            let ended = center.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                                           object: scroll, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.attachment == token else { return }
                    self.observe(token: token)
                    self.cancelSettle()
                    self.signal(token: token)
                }
            }
            notificationTokens.append(ended)
        }
        self.callback = callback
        observe(token: token)
    }

    /// - Input: current native attachment token. - Output: no value.
    /// - What: scalar transition wake or one coalesced settled-away signal.
    /// - Dependencies: observeNativeViewport, scheduleSettle, signal.
    func observe(token: UUID) {
        guard attachment == token, let controller else { return }
        let event = controller.observeNativeViewport(token: token)
        if event.transition && (!inputSettlePending || event.isAway || !event.hasSample) { signal(token: token) }
        if event.movedAway {
            noteMotion(token: token)
        } else if !event.hasSample || (!event.isAway && !inputSettlePending) {
            cancelSettle()
        }
    }

    /// - Input: exact owner-local input attachment. - Output: one coalesced settled wake.
    /// - What: preserves a debounce for actual input at an unchanged physical bottom.
    /// - Dependencies: noteMotion, exact attachment token.
    func requestInputSettle(token: UUID) {
        guard attachment == token, controller != nil else { return }
        inputSettlePending = true
        noteMotion(token: token)
    }

    /// - Input: actual native motion/input token. - Output: updated single settle timestamp.
    /// - What: no new task per event; create one outstanding ticket only if absent.
    /// - Dependencies: ContinuousClock, scheduleSettle.
    private func noteMotion(token: UUID) {
        lastAwayMotion = .now
        if settleTicket == nil {
            let ticket = UUID()
            settleTicket = ticket
            scheduleSettle(token: token, ticket: ticket)
        }
    }

    /// - Input: exact attachment and settle ticket. - Output: one deferred local check.
    /// - What: waits for a physical away viewport to be stable; never scans rows.
    /// - Dependencies: DispatchQueue.main, settleIfReady.
    private func scheduleSettle(token: UUID, ticket: UUID) {
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(120)) { [weak self] in
            self?.settleIfReady(token: token, ticket: ticket)
        }
    }

    /// - Input: scheduled exact attachment and ticket. - Output: no value.
    /// - What: re-arms only the outstanding debounce while movement continues, otherwise wakes once.
    /// - Dependencies: ContinuousClock, cancelSettle, signal.
    private func settleIfReady(token: UUID, ticket: UUID) {
        guard attachment == token, settleTicket == ticket, let lastAwayMotion else { return }
        guard lastAwayMotion.duration(to: .now) >= settleDelay else {
            scheduleSettle(token: token, ticket: ticket)
            return
        }
        cancelSettle()
        signal(token: token)
    }

    /// - Input: current settle state. - Output: no value.
    /// - What: invalidates pending scheduled settle without a second timer.
    /// - Dependencies: settleTicket, lastAwayMotion.
    private func cancelSettle() {
        settleTicket = nil
        lastAwayMotion = nil
        inputSettlePending = false
    }

    /// - Input: current native attachment token. - Output: one coalesced main-queue wake.
    /// - What: never publishes row or UI state in a native layout callback.
    /// - Dependencies: DispatchQueue.main, exact signal ticket.
    private func signal(token: UUID) {
        guard attachment == token, signalTicket == nil else { return }
        let ticket = UUID()
        signalTicket = ticket
        DispatchQueue.main.async { [weak self] in
            guard let self, self.attachment == token, self.signalTicket == ticket else { return }
            self.signalTicket = nil
            self.callback?()
        }
    }

    /// - Input: this wake coordinator’s observer/ticket state. - Output: no value.
    /// - What: drops only its local observers and delayed wake authority.
    /// - Dependencies: NotificationCenter, cancelSettle.
    func detach() {
        for observer in notificationTokens { NotificationCenter.default.removeObserver(observer) }
        notificationTokens.removeAll()
        attachment = nil
        signalTicket = nil
        cancelSettle()
        callback = nil
        controller = nil
        window = nil
        scroll = nil
    }
}
