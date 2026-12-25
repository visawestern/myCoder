import AppKit
import MyCoderServices

/// One document marker's weak native attachment for passive lazy row sampling.
/// No global selected scroll and no additional observer.
@MainActor
final class PassiveLazyNativeAttachment {
    let lease: PassiveChatRemountLedger.Lease
    weak var marker: NSView?
    weak var scroll: NSScrollView?
    weak var clip: NSClipView?
    weak var document: NSView?
    weak var window: NSWindow?

    init(lease: PassiveChatRemountLedger.Lease, marker: NSView, scroll: NSScrollView,
         clip: NSClipView, document: NSView, window: NSWindow) {
        self.lease = lease
        self.marker = marker
        self.scroll = scroll
        self.clip = clip
        self.document = document
        self.window = window
    }

    /// - Input: existing weak attachment. - Output: exact currently coherent native scroller or nil.
    /// - What: reject replaced, detached or foreign native views.
    /// - Dependencies: AppKit ancestry and weak owner.
    func currentScroll() -> NSScrollView? {
        guard let marker, let scroll, let clip, let document, let window,
              marker.window === window, scroll.window === window,
              marker.enclosingScrollView === scroll, scroll.contentView === clip,
              scroll.documentView === document, marker.isDescendant(of: document),
              !marker.isHiddenOrHasHiddenAncestor else { return nil }
        return scroll
    }
}

extension PassiveChatRemountLedger {
    /// - Input: existing document marker's actual current attachment.
    /// - Output: weak metadata for the exact active lease.
    /// - What: no geometry scan or new observer; stale markers cannot replace it.
    /// - Dependencies: current remount lease and coherent native mapping.
    func recordLazyNativeMapping(lease: Lease, marker: NSView, scroll: NSScrollView,
                                 clip: NSClipView, document: NSView, window: NSWindow) {
        guard activeLease == lease, lease.scope != nil else { return }
        if let attachment = lazyNativeAttachment, attachment.lease == lease,
           attachment.marker === marker, attachment.currentScroll() === scroll { return }
        lazyNativeAttachment = PassiveLazyNativeAttachment(
            lease: lease, marker: marker, scroll: scroll, clip: clip, document: document, window: window)
    }

    /// - Input: exact marker teardown. - Output: release only its native metadata.
    /// - What: late callbacks cannot clear a newer attachment.
    /// - Dependencies: active lease, original marker identity.
    func clearLazyNativeMapping(lease: Lease, marker: NSView) {
        guard let attachment = lazyNativeAttachment, attachment.lease == lease,
              attachment.marker === marker else { return }
        lazyNativeAttachment = nil
    }

    /// - Input: currently active remount lease. - Output: actual local mapping or nil.
    /// - What: no global bridge lookup or native object retention.
    /// - Dependencies: weak native document owner.
    package func currentMapping(lease: Lease) -> ChatScrollPrependMapping? {
        guard let scroll = currentLazyNativeScroll(lease: lease) else { return nil }
        return ChatScrollPrependMapping(scrollView: scroll)
    }

    /// - Input: exact current lease. - Output: coherent native scroller only.
    /// - What: used synchronously by passive lazy row capture/correction.
    /// - Dependencies: active remount owner and weak attachment.
    func currentLazyNativeScroll(lease: Lease) -> NSScrollView? {
        guard activeLease == lease, let attachment = lazyNativeAttachment, attachment.lease == lease else { return nil }
        return attachment.currentScroll()
    }
}
