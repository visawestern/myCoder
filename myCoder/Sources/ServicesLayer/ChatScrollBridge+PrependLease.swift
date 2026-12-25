import AppKit
import Foundation

/// Exact identity of the actual native scroll hierarchy. The stock bridge
/// may operate on an unmounted fixture; an exclusive local handoff may not.
package struct ChatScrollPrependMapping: Equatable, Sendable {
    package let scroll: ObjectIdentifier
    package let clip: ObjectIdentifier
    package let document: ObjectIdentifier
    package let window: ObjectIdentifier?

    /// - Input: the actual native scroller, not a remembered global selection.
    /// - Output: exact coherent native hierarchy identities or nil.
    /// - What: allow the existing unmounted stock compensation, but no mixed window.
    /// - Dependencies: AppKit scroll, clip, document and window identity.
    @MainActor
    package init?(scrollView: NSScrollView) {
        let clip = scrollView.contentView
        guard let document = scrollView.documentView,
              clip.window === scrollView.window, document.window === scrollView.window else { return nil }
        self.scroll = ObjectIdentifier(scrollView)
        self.clip = ObjectIdentifier(clip)
        self.document = ObjectIdentifier(document)
        self.window = scrollView.window.map(ObjectIdentifier.init)
    }
}

/// One legacy compensation reservation; identity-only, no retained native view.
package struct ChatScrollLegacyPrependLease: Equatable, Sendable {
    package let token: UUID
    package let mapping: ChatScrollPrependMapping
}

/// Weak actual native objects prevent an address reuse from reviving a lease.
@MainActor
final class ChatScrollPrependOwner {
    let lease: ChatScrollLegacyPrependLease
    let requiresOwnedRowCorrection: Bool
    private weak var scroll: NSScrollView?
    private weak var clip: NSClipView?
    private weak var document: NSView?
    private weak var window: NSWindow?

    init(lease: ChatScrollLegacyPrependLease, scroll: NSScrollView, requiresOwnedRowCorrection: Bool) {
        self.lease = lease
        self.requiresOwnedRowCorrection = requiresOwnedRowCorrection
        self.scroll = scroll
        self.clip = scroll.contentView
        self.document = scroll.documentView
        self.window = scroll.window
    }

    /// - Input: current actual bridge scroll hierarchy.
    /// - Output: true only for the same live weak references and mapping.
    /// - What: reject detached, reparented or replaced native objects.
    /// - Dependencies: weak AppKit objects and exact mapping.
    func matches(_ candidate: NSScrollView?) -> Bool {
        guard let candidate, scroll === candidate, let clip, candidate.contentView === clip,
              let document, candidate.documentView === document, candidate.window === window else { return false }
        return ChatScrollPrependMapping(scrollView: candidate) == lease.mapping
    }
}

extension ChatScrollBridge {
    /// - Input: stock row frames and current exact mounted local native mapping.
    /// - Output: the reservation token for this same bridge/native hierarchy, or nil.
    /// - What: arm the usual legacy compensation; mismatched requests never replace another owner.
    /// - Dependencies: actual bound scroll and existing legacy anchor math.
    @discardableResult
    package func armPrependAnchorOwned(rowFrames: [String: CGRect] = [:],
                                       expectedMapping: ChatScrollPrependMapping,
                                       now: Date = Date()) -> ChatScrollLegacyPrependLease? {
        guard expectedMapping.window != nil else { return nil }
        return armLegacyPrependAnchor(rowFrames: rowFrames, expectedMapping: expectedMapping, now: now,
                                      requiresOwnedRowCorrection: true)
    }

    /// - Input: stock frames and current captured mapping, including unmounted fixture fallback.
    /// - Output: exact reservation with the existing height and row anchors.
    /// - What: retain the original compensation calculations; attach weak owner metadata only.
    /// - Dependencies: ChatPrependAnchor, ChatPrependRowAnchor, native clip.
    func armLegacyPrependAnchor(rowFrames: [String: CGRect], expectedMapping: ChatScrollPrependMapping,
                                now: Date, requiresOwnedRowCorrection: Bool = false) -> ChatScrollLegacyPrependLease? {
        guard let scrollView = passiveBoundScrollView, let document = scrollView.documentView,
              ChatScrollPrependMapping(scrollView: scrollView) == expectedMapping else { return nil }
        let lease = ChatScrollLegacyPrependLease(token: UUID(), mapping: expectedMapping)
        prependOwner = ChatScrollPrependOwner(lease: lease, scroll: scrollView,
                                              requiresOwnedRowCorrection: requiresOwnedRowCorrection)
        prependAnchor = ChatPrependAnchor(
            documentHeight: document.frame.height,
            expiresAt: now.addingTimeInterval(ChatPrependAnchor.lifetime))
        prependCompensated = false
        let clip = scrollView.contentView.bounds
        prependRowAnchor = ChatPrependRowAnchor.topVisible(
            frames: rowFrames, offsetY: clip.origin.y,
            viewportHeight: clip.height, now: now)
        return lease
    }

    /// - Input: exact previously issued legacy compensation lease.
    /// - Output: whether this reservation still owns the bridge and actual native mapping.
    /// - What: no global lookup, focus change, or scroll mutation.
    /// - Dependencies: current weak owner and unique lease.
    package func ownsLegacyPrepend(_ lease: ChatScrollLegacyPrependLease) -> Bool {
        guard let owner = prependOwner, owner.lease == lease else { return false }
        return owner.matches(passiveBoundScrollView)
    }

    /// - Input: actual current same-panel row frame publication and its exact lease.
    /// - Output: true only if the original legacy row correction moved its clip.
    /// - What: do not accept delayed row frames from another panel or another lease.
    /// - Dependencies: exact lease ownership and original row correction math.
    @discardableResult
    package func correctPrependRowOwned(frames: [String: CGRect], lease: ChatScrollLegacyPrependLease,
                                        now: Date = Date()) -> Bool {
        guard prependOwner?.requiresOwnedRowCorrection == true, ownsLegacyPrepend(lease) else { return false }
        return correctLegacyPrependRow(frames: frames, now: now)
    }

    /// - Input: existing stock row frames and time, after ownership admission.
    /// - Output: true only if the original residual correction moved the clip.
    /// - What: one shared implementation for stock and exact owned row callbacks.
    /// - Dependencies: current ownership, row anchor and original correction math.
    func correctLegacyPrependRow(frames: [String: CGRect], now: Date) -> Bool {
        guard let anchor = prependRowAnchor, hasCurrentLegacyPrepend() else { return false }
        guard now < anchor.expiresAt, !isUserScrolling(now: now), let scrollView = passiveBoundScrollView else {
            prependRowAnchor = nil
            return false
        }
        guard prependCompensated, let frame = frames[anchor.id] else { return false }
        let clip = scrollView.contentView
        guard let target = anchor.correctedOffset(
            rowMinY: frame.minY, currentOffsetY: clip.bounds.origin.y) else { return false }
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: target))
        scrollView.reflectScrolledClipView(clip)
        return true
    }

    /// - Input: exact lease after successful same-owner local residual correction.
    /// - Output: true only if its legacy compensation was cleared.
    /// - What: a late foreign or old lease never disarms a newer ordinary reservation.
    /// - Dependencies: ownsLegacyPrepend and existing disarm.
    @discardableResult
    package func finishPrependIfOwned(_ lease: ChatScrollLegacyPrependLease) -> Bool {
        guard ownsLegacyPrepend(lease) else { return false }
        disarmPrependAnchors()
        return true
    }

    /// - Input: actual current or newly bound native scroll hierarchy.
    /// - Output: old mismatched compensation cleared (never an unrelated new reservation).
    /// - What: only a changed physical owner invalidates the existing lease.
    /// - Dependencies: current weak owner and exact mapping.
    func invalidateLegacyPrependIfMappingChanged(for candidate: NSScrollView?) {
        guard let owner = prependOwner, !owner.matches(candidate) else { return }
        disarmPrependAnchors()
    }

    /// - Input: current bound native hierarchy.
    /// - Output: true if existing legacy compensation is still safe to apply.
    /// - What: deny stale geometry even before a new bind/sample arrives.
    /// - Dependencies: current exact weak ownership.
    func hasCurrentLegacyPrepend() -> Bool {
        invalidateLegacyPrependIfMappingChanged(for: passiveBoundScrollView)
        return prependOwner != nil
    }
}
