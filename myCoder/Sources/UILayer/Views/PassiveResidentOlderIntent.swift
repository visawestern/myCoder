import CoreGraphics
import MyCoderServices

/// One real owner-local older input version, not a layout callback. Wheel
/// packets are coalesced by the caller; a subsequent settle cannot consume
/// that same input again merely because the expanded body remains near top.
@MainActor
struct PassiveResidentOlderIntent {
    private(set) var consumedVersion: UInt64?

    /// - Input: current genuine user scroll version.
    /// - Output: true only for a new nonzero version.
    /// - What: query without consuming the input.
    /// - Dependencies: owner-local consumed version.
    func mayClaim(version: UInt64) -> Bool { version != 0 && consumedVersion != version }

    /// - Input: known local input direction, or exact same-extent native snapshots.
    /// - Output: older intent only from explicit direction or physical upward motion.
    /// - What: unknown, downward and layout-only motion do not reveal another group.
    /// - Dependencies: genuine local input version and physical pixel scale.
    static func isOlder(explicit: Bool?, origin: ChatScrollBridge.Snapshot?,
                        current: ChatScrollBridge.Snapshot, scale: CGFloat) -> Bool {
        if let explicit { return explicit }
        guard let origin, scale.isFinite, scale > 0,
              origin.viewportHeight.isFinite, origin.viewportHeight > 0,
              current.viewportHeight == origin.viewportHeight,
              origin.maxOffsetY.isFinite, current.maxOffsetY.isFinite,
              abs(origin.maxOffsetY - current.maxOffsetY) < 1 / scale,
              origin.offsetY.isFinite, current.offsetY.isFinite else { return false }
        return origin.offsetY - current.offsetY >= 1 / scale
    }

    /// - Input: actual current unconsumed older input that is about to reveal.
    /// - Output: one once-only authorization for this input's bounded group.
    /// - What: repeated settle/remount/layout callbacks cannot duplicate it.
    /// - Dependencies: original local version and direction.
    mutating func claim(version: UInt64, isOlder: Bool) -> Bool {
        guard isOlder, mayClaim(version: version) else { return false }
        consumedVersion = version
        return true
    }
}
