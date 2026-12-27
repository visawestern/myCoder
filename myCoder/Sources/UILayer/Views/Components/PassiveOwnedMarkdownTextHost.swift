import AppKit
import Foundation
import MyCoderServices

/// SwiftUI owns this shell; the shell, not SwiftUI, owns its NSTextView
/// child. Idle retirement can remove only its own actual obsolete child.
/// A cached empty shell retains its measured size but not the text layout.
@MainActor
final class PassiveOwnedMarkdownTextHost: NSView {
    private(set) var child: PathClickTextView?
    private var visit: PassiveLazyOwnedTextPublication.Visit?
    private var receipt: PassiveTextPoolRowReceipt?
    private var lastMeasuredSize: CGSize?
    private weak var lastScroll: NSScrollView?
    private weak var lastDocument: NSView?

    /// - Input: actual mount or unmount of the shell.
    /// - Output: weak identity of the most recent mounted document.
    /// - What: a cached shell may have already left the window when the trim commits.
    /// - Dependencies: enclosingScrollView and NSWindow.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            lastScroll = enclosingScrollView
            lastDocument = lastScroll?.documentView
        }
    }

    override init(frame frameRect: NSRect) { super.init(frame: frameRect) }
    required init?(coder: NSCoder) { return nil }

    override var isFlipped: Bool { true }

    /// - Input: current SwiftUI shell bounds.
    /// - Output: one child frame.
    /// - What: reuse AppKit’s native text layout at the measured width.
    /// - Dependencies: NSView.
    override func layout() {
        super.layout()
        if let child, child.frame != bounds { child.frame = bounds }
        if window != nil, let scroll = enclosingScrollView {
            lastScroll = scroll
            lastDocument = scroll.documentView
        }
    }

    override var intrinsicContentSize: NSSize {
        lastMeasuredSize ?? NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    /// - Input: actual measured leaf size from existing TextKit sizing.
    /// - Output: retain only its finite layout dimensions.
    /// - What: empty stale shells never force an estimated geometry change.
    /// - Dependencies: prior real measured text layout.
    func recordMeasuredSize(_ size: CGSize) {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        lastMeasuredSize = size
    }

    /// - Input: a cached shell queried while its old child is retired.
    /// - Output: the prior measured dimensions, not a recreated native layout.
    /// - What: stale update/sizeThatFits cannot borrow another row's pooled child.
    /// - Dependencies: actual previously measured size or unchanged shell bounds.
    var retiredMeasuredSize: CGSize? {
        if let lastMeasuredSize { return lastMeasuredSize }
        let size = bounds.size
        return size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : nil
    }

    /// - Input: exact current lazy row offer, native factory and existing update.
    /// - Output: existing owned child or one newly made leaf under this admitted visit.
    /// - What: stale/missing/foreign membership cannot create or mutate a child.
    ///   A different genuinely current row is an ordinary SwiftUI rebind,
    ///   not an idle-retirement authorization or derived-cache release.
    /// - Dependencies: current publication, scene lease and common renderer.
    func bind(visit: PassiveLazyOwnedTextPublication.Visit, receipt: PassiveTextPoolRowReceipt,
              make: () -> PathClickTextView, update: (PathClickTextView) -> Void) -> PathClickTextView? {
        guard let authority = visit.authority, authority.admits(visit),
              receipt.display == visit.stamp.owner,
              receipt.display.chatID.utf8.elementsEqual(visit.stamp.owner.chatID.utf8),
              receipt.messageID.utf8.elementsEqual(visit.rowID.utf8) else { return nil }
        if let previousVisit = self.visit, previousVisit.authority !== authority {
            previousVisit.authority?.unregister(self)
        }
        if let existing = child, self.receipt != receipt {
            guard detachOwnedChild(existing) else { return nil }
            lastMeasuredSize = nil
        }
        let text: PathClickTextView
        if let child {
            guard child.superview === self, child.renderPoolRowReceipt == receipt,
                  let pool = child.renderPool, let authorization = child.renderPoolReturnAuthorization,
                  authorization.ownerID == receipt.display.windowID, authorization.isAuthorized(for: pool) else { return nil }
            text = child
        } else {
            let created = make()
            guard created.superview == nil, created.window == nil,
                  created.renderPoolRowReceipt == receipt,
                  let pool = created.renderPool, let authorization = created.renderPoolReturnAuthorization,
                  authorization.ownerID == receipt.display.windowID,
                  authorization.isAuthorized(for: pool) else {
                // Never attach a foreign or anonymous leaf to an opted-in
                // shell. The actual caller owns reconstruction on a new visit.
                return nil
            }
            addSubview(created)
            created.autoresizingMask = [.width, .height]
            created.frame = bounds
            child = created
            text = created
        }
        self.visit = visit
        self.receipt = receipt
        authority.register(self, visit: visit)
        update(text)
        #if DEBUG
        authority.evidence?.noteRestore(text)
        #endif
        return text
    }

    /// - Input: actual SwiftUI dismantle of this shell.
    /// - Output: one actual owned child return if still present.
    /// - What: already retired shells cannot return the old child twice.
    /// - Dependencies: true shell ownership, actual physical detachment.
    func dismantleOwnedContent() {
        visit?.authority?.unregister(self)
        visit = nil
        receipt = nil
        if let child { _ = detachOwnedChild(child) }
    }

    /// - Input: one registered removed row fragment and actual old native scroll.
    /// - Output: true only when its child is not in native text interaction.
    /// - What: check before publishing a smaller SwiftUI body, not just after
    ///   acknowledgement: framework dismantle can otherwise erase the selection.
    ///   A provably different detached old document does not protect this body.
    /// - Dependencies: exact registered visit, native ownership and text state.
    func permitsIdleRemoval(visit expected: PassiveLazyOwnedTextPublication.Visit, scroll: NSScrollView) -> Bool {
        guard let child else { return true }
        guard let visit, let receipt, let authority = expected.authority,
              visit.authority === authority, visit.stamp == expected.stamp,
              visit.rowID.utf8.elementsEqual(expected.rowID.utf8),
              receipt.display == expected.stamp.owner,
              receipt.display.chatID.utf8.elementsEqual(expected.stamp.owner.chatID.utf8),
              receipt.messageID.utf8.elementsEqual(expected.rowID.utf8),
              let actual = child.renderPoolRowReceipt, actual == receipt,
              actual.display.chatID.utf8.elementsEqual(receipt.display.chatID.utf8),
              actual.messageID.utf8.elementsEqual(receipt.messageID.utf8),
              child.superview === self, child.renderPoolOwnerID == receipt.display.windowID,
              let pool = child.renderPool,
              let authorization = child.renderPoolReturnAuthorization,
              authorization.ownerID == receipt.display.windowID, authorization.isAuthorized(for: pool),
              let window = scroll.window, let document = scroll.documentView else { return false }
        let focused = ownsFirstResponder(window: window, child: child)
        if self.window == nil, child.window == nil {
            if focused { return false }
            if let lastScroll, let lastDocument, lastScroll !== scroll, lastDocument !== document {
                return true
            }
            // Cached, never-mounted or partially detached leaf: retain it
            // whenever actual native selection or composition survives.
            return child.selectedRange().length == 0 && !child.hasMarkedText()
        }
        guard self.window === window, child.window === window, enclosingScrollView === scroll,
              isDescendant(of: document) else { return false }
        return child.selectedRange().length == 0 && !child.hasMarkedText() && !focused
    }

    /// - Input: exact post-ack removed membership and actual still-current native scroll.
    /// - Output: true only for an actual physical detach of this obsolete owned child.
    /// - What: do not remove the SwiftUI-owned shell, a visible/selected/focused
    ///   child, another owner's layout, or anything outside the proved document.
    /// - Dependencies: source-fenced retirement permit and real clip/window geometry.
    func retireOwnedChild(_ retirement: PassiveLazyOwnedTextPublication.Retirement, scroll: NSScrollView) -> Bool {
        guard let visit, let receipt, let child, visit.authority === retirement.authority,
              retirement.authority.stillRetires(retirement, visit: visit),
              receipt.display == retirement.current.scope.owner,
              receipt.display.chatID.utf8.elementsEqual(retirement.current.scope.owner.chatID.utf8),
              receipt.messageID.utf8.elementsEqual(visit.rowID.utf8),
              child.renderPoolRowReceipt == receipt,
              let pool = child.renderPool, let authorization = child.renderPoolReturnAuthorization,
              authorization.ownerID == receipt.display.windowID, authorization.isAuthorized(for: pool),
              child.superview === self, let window = scroll.window,
              let document = scroll.documentView,
              ChatScrollPrependMapping(scrollView: scroll) == retirement.viewport.mapping,
              child.selectedRange().length == 0, !child.hasMarkedText(),
              !ownsFirstResponder(window: window, child: child) else { return false }
        if self.window == nil, child.window == nil {
            guard lastScroll === scroll, lastDocument === document else { return false }
        } else {
            guard self.window === window, child.window === window, enclosingScrollView === scroll,
                  isDescendant(of: document), isOutsideClip(view: self, clip: scroll.contentView),
                  isOutsideClip(view: child, clip: scroll.contentView) else { return false }
        }
        return detachOwnedChild(child)
    }

    /// - Input: actual native window/responder. - Output: whether this leaf is focused.
    /// - What: never retire text that still owns selection interaction.
    /// - Dependencies: genuine AppKit first responder.
    private func ownsFirstResponder(window: NSWindow, child: PathClickTextView) -> Bool {
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder === child || responder.isDescendant(of: child)
    }

    /// - Input: actual shell/child geometry in the current native clip.
    /// - Output: true only for a coherent fully non-intersecting positive rectangle.
    /// - What: missing/zero/nonfinite geometry never proves invisibility.
    /// - Dependencies: current actual AppKit convert/bounds.
    private func isOutsideClip(view: NSView, clip: NSClipView) -> Bool {
        let rect = view.convert(view.bounds, to: clip)
        let viewport = clip.bounds
        guard rect.width > 0, rect.height > 0, viewport.width > 0, viewport.height > 0,
              [rect.minX, rect.maxX, rect.minY, rect.maxY, viewport.minX, viewport.maxX,
               viewport.minY, viewport.maxY].allSatisfy(\.isFinite) else { return false }
        let overlap = rect.intersection(viewport)
        return overlap.isNull || overlap.width <= 0 || overlap.height <= 0
    }

    /// - Input: this shell's actually owned child, never a SwiftUI-owned root.
    /// - Output: actual detached native leaf and its genuine one-use pool return.
    /// - What: no fake dismantle, no shell removal, no retention of the old
    ///   native view after removal, no duplicate return upon late dismantle.
    /// - Dependencies: owned child, real native detachment and existing pool lifecycle.
    private func detachOwnedChild(_ expected: PathClickTextView) -> Bool {
        guard child === expected, expected.superview === self else { return false }
        recordMeasuredSize(bounds.size)
        expected.removeFromSuperview()
        guard expected.superview == nil, expected.window == nil else { return false }
        child = nil
        expected.clearProseTiming()
        expected.retirePoolMountForNativeReturn()
        guard let key = expected.renderPoolKey else { return true }
        let pool = expected.renderPool
        if let authorization = expected.renderPoolReturnAuthorization,
           authorization.ownerID == expected.renderPoolOwnerID {
            pool?.enqueue(expected, key: key, authorization: authorization, rowReceipt: expected.renderPoolRowReceipt)
        }
        return true
    }
}
