import AppKit

extension PassiveLazyNativeRowSample {
    /// - Input: another actual native scalar receipt.
    /// - Output: true only for the same local clip, scale and viewport extent.
    /// - What: never permit a cross-window, remount or resized-view correction.
    /// - Dependencies: native lease and mapping.
    package func hasSameAttachment(as other: Self) -> Bool {
        lease == other.lease && mapping == other.mapping
            && scale == other.scale && scale.isFinite && scale > 0 && viewportHeight == other.viewportHeight
    }
}

extension PassiveLazyRowRegistry {
    /// - Input: actual wheel window/location and current scene's marker stamp.
    /// - Output: true only for the exact actual local clip, even without a realized row.
    /// - What: a foreign window or location outside this clip cannot authorize
    ///   the new navigation, nor masquerade as its stock-only no-marker fallback.
    /// - Dependencies: actual remount lease and native scroll/clip.
    package func ownsWheel(window: NSWindow?, location: NSPoint, stamp: PassiveLazyPrependStamp,
                           ledger: PassiveChatRemountLedger) -> Bool {
        guard self.stamp == stamp, let window, let lease = ledger.activeLease, let scope = lease.scope,
              scope.sceneID == stamp.owner.windowID,
              scope.chatID.utf8.elementsEqual(stamp.owner.chatID.utf8),
              scope.projectRoot.utf8.elementsEqual(stamp.projectRoot.utf8),
              let scroll = ledger.currentLazyNativeScroll(lease: lease), scroll.window === window,
              scroll.contentView.window === window else { return false }
        let clip = scroll.contentView
        return clip.bounds.contains(clip.convert(location, from: nil))
    }

    /// - Input: an owned wheel event and actual current marker registry.
    /// - Output: exact materialized local reading row, if available.
    /// - What: the absence of a realized marker is distinct from foreign input.
    /// - Dependencies: ownsWheel and actual native row sample.
    package func wheelSample(window: NSWindow?, location: NSPoint, stamp: PassiveLazyPrependStamp,
                             ledger: PassiveChatRemountLedger) -> PassiveLazyNativeRowSample? {
        guard ownsWheel(window: window, location: location, stamp: stamp, ledger: ledger),
              let lease = ledger.activeLease, let sample = visibleAnchor(stamp: stamp, ledger: ledger),
              sample.lease == lease, !sample.isAtPhysicalBottom else { return nil }
        return sample
    }
}
