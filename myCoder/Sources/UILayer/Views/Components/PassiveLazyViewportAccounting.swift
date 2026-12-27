import AppKit
import Foundation
import MyCoderServices

/// Scalar observations from the exact local native clip. This is deliberately
/// not row visibility, a timer, cache eviction or a canonical history owner.
struct PassiveLazyViewportSample: Equatable {
    let lease: PassiveChatRemountLedger.Lease
    let mapping: ChatScrollPrependMapping
    let clipBounds: CGRect
    let documentBounds: CGRect
    let visibleDocumentRect: CGRect
    let offsetY: CGFloat
    let maxOffsetY: CGFloat
    let scale: CGFloat
    /// Some window region is reported visible; not per-row compositor visibility.
    let isWindowVisibleOnScreen: Bool

    var isAtPhysicalBottom: Bool {
        ChatScrollLogic.isAtPhysicalBottom(offsetY: offsetY, maxOffsetY: maxOffsetY, backingScale: scale)
    }

    var isScrollable: Bool { maxOffsetY >= 1 / scale }

    /// - Input: measured document and visible rect, signed scroll position and physical pixel scale.
    /// - Output: true only while a real part of this document intersects the viewport.
    /// - What: AppKit can leave the clip above content zero after a lazy height update.
    ///   Keep that signed position for visible markers. Never clamp it to a bottom or an anchor.
    /// - Dependencies: matching document coordinates, finite positive sizes and scale checked by the caller.
    static func admits(offset: CGFloat, maximum: CGFloat, scale: CGFloat, visible: CGRect, bounds: CGRect) -> Bool {
        guard offset.isFinite, maximum.isFinite, offset <= maximum + 1 / scale else { return false }
        return offset >= 0 || (maximum >= 1 / scale && visible.intersects(bounds))
    }
}

/// A small scene-local epoch recorder. Bounds/frame/window notifications
/// supply scalar changes; no row scan, task, UI publisher or retained native
/// object exists here. A future deadline must separately prove input and
/// actual row encounters; this epoch alone cannot authorize release.
@MainActor
final class PassiveLazyViewportAccounting {
    private var enabledLease: PassiveChatRemountLedger.Lease?
    private var closedLease: PassiveChatRemountLedger.Lease?
    private(set) var sample: PassiveLazyViewportSample?
    private(set) var epoch: UInt64 = 0

    /// - Input: a renewed exact native document lease.
    /// - Output: invalidated prior scalar authority.
    /// - What: old or closing attachments cannot become the next receipt.
    /// - Dependencies: observe.
    func reset() {
        enabledLease = nil
        closedLease = nil
        observe(nil)
    }

    /// - Input: exact currently mounted lazy attachment.
    /// - Output: true if that attachment may supply geometry.
    /// - What: a closing lease never resurrects through another layout notification.
    /// - Dependencies: current and closed leases.
    func enable(_ lease: PassiveChatRemountLedger.Lease) -> Bool {
        guard closedLease != lease else { return false }
        if enabledLease != lease {
            enabledLease = lease
            observe(nil)
        }
        return true
    }

    /// - Input: exact retiring or non-lazy attachment.
    /// - Output: no retained scalar authority from it.
    /// - What: stale teardown cannot invalidate another native document.
    /// - Dependencies: enabled lease.
    func disable(_ lease: PassiveChatRemountLedger.Lease) {
        guard enabledLease == lease else { return }
        enabledLease = nil
        observe(nil)
    }

    /// - Input: the exact native window-closing lease.
    /// - Output: immediate permanent invalidation for that lease.
    /// - What: no later capture while the NSWindow is closing is accepted.
    /// - Dependencies: disable.
    func close(_ lease: PassiveChatRemountLedger.Lease) {
        closedLease = lease
        disable(lease)
    }

    /// - Input: requested current lease.
    /// - Output: whether an actual lazy marker enabled it and it is not closing.
    /// - What: no on-demand acquisition of a different native owner.
    /// - Dependencies: enabled and closed leases.
    func accepts(_ lease: PassiveChatRemountLedger.Lease) -> Bool {
        enabledLease == lease && closedLease != lease
    }

    /// - Input: exact local geometry or unavailable native attachment.
    /// - Output: no value; changes the bounded scalar epoch only if state changes.
    /// - What: one physical pixel, viewport resize, visibility or remount
    ///   revokes an old sample. Repeated stationary geometry does not restart it.
    /// - Dependencies: exact native sample equality.
    func observe(_ next: PassiveLazyViewportSample?) {
        guard next != sample else { return }
        sample = next
        epoch &+= 1
    }
}

extension PassiveChatRemountLedger {
    /// - Input: native marker's current exact lease and whether this is a lazy attachment.
    /// - Output: actual scalar observation without any reader/UI mutation.
    /// - What: existing bounds/frame callbacks record only O(1) geometry;
    ///   eager's separate viewport controller remains unchanged.
    /// - Dependencies: existing local weak mapping and lazy accounting.
    func recordLazyViewport(lease: Lease, enabled: Bool) {
        guard activeLease == lease else { return }
        guard enabled else {
            lazyViewportAccounting.disable(lease)
            return
        }
        guard lazyViewportAccounting.enable(lease) else { return }
        lazyViewportAccounting.observe(lazyViewportSample(lease: lease))
    }

    /// - Input: exact local native window closing notification.
    /// - Output: no current lazy viewport from that generation.
    /// - What: stale callbacks cannot close a new lease.
    /// - Dependencies: active lease and lazy accounting.
    func closeLazyViewport(lease: Lease) {
        guard activeLease == lease else { return }
        lazyViewportAccounting.close(lease)
    }

    /// - Input: exact actual viewport owner and requested lease.
    /// - Output: current native scalar sample and its movement/visibility epoch.
    /// - What: only the already enabled native marker can refresh its sample.
    /// - Dependencies: exact lease, local native geometry and accounting.
    func currentLazyViewport(lease: Lease) -> (sample: PassiveLazyViewportSample, epoch: UInt64)? {
        guard activeLease == lease, lazyViewportAccounting.accepts(lease) else { return nil }
        let sample = lazyViewportSample(lease: lease)
        lazyViewportAccounting.observe(sample)
        guard let sample else { return nil }
        return (sample, lazyViewportAccounting.epoch)
    }

    /// - Input: actual local remount lease.
    /// - Output: native geometry, including real screen/window visibility, or nil.
    /// - What: no global bridge, fabricated points, or retained AppKit object.
    /// - Dependencies: same weak document/clip/window and physical geometry.
    private func lazyViewportSample(lease: Lease) -> PassiveLazyViewportSample? {
        guard let scroll = currentLazyNativeScroll(lease: lease), let document = scroll.documentView,
              let window = scroll.window, scroll.contentView.window === window,
              document.window === window, let mapping = ChatScrollPrependMapping(scrollView: scroll) else { return nil }
        let clip = scroll.contentView
        let bounds = document.bounds
        let visible = document.convert(clip.bounds, from: clip)
        let scale = window.backingScaleFactor
        guard Self.positiveLazyViewport(bounds), Self.positiveLazyViewport(visible),
              Self.positiveLazyViewport(clip.bounds), abs(visible.height - clip.bounds.height) < 0.001,
              abs(visible.width - clip.bounds.width) < 0.001,
              abs(document.frame.height - bounds.height) < 0.001, scale.isFinite, scale > 0 else { return nil }
        let offset = document.isFlipped ? visible.minY - bounds.minY : bounds.maxY - visible.maxY
        let maximum = ChatScrollMath.maxOffset(contentHeight: bounds.height, viewportHeight: visible.height)
        guard PassiveLazyViewportSample.admits(offset: offset, maximum: maximum, scale: scale,
                                               visible: visible, bounds: bounds) else { return nil }
        let isVisible = window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
            && window.screen.map { window.frame.intersects($0.frame) } == true
        return .init(lease: lease, mapping: mapping, clipBounds: clip.bounds, documentBounds: bounds,
                     visibleDocumentRect: visible, offsetY: offset, maxOffsetY: maximum, scale: scale,
                     isWindowVisibleOnScreen: isVisible)
    }

    /// - Input: native clip/document rectangle.
    /// - Output: valid finite positive-area geometry.
    /// - What: insufficient layout never becomes viewport authority.
    /// - Dependencies: CGRect.
    private static func positiveLazyViewport(_ rect: CGRect) -> Bool {
        !rect.isNull && rect.width > 0 && rect.height > 0 && rect.minX.isFinite && rect.maxX.isFinite
            && rect.minY.isFinite && rect.maxY.isFinite
    }
}
