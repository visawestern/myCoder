import Foundation

/// Feature flag for worktree workers. Off by default: parallel write workers
/// only run when the user explicitly enables them, and the flag is read at
/// the launch point (never in the UI alone).
enum WorktreeWorkerSettingsLogic {

    static let defaultEnabled = false

    ///   older build).
    /// - Input: the stored optional setting (nil in settings saved by an
    /// - Output: whether worktree workers are enabled.
/// - What: nil means off
/// - Dependencies: defaultEnabled
    static func resolved(enabled: Bool?) -> Bool {
        enabled ?? defaultEnabled
    }

    /// - Input: the flag, the parallel cap and how many worktree workers run.
    /// - Output: true when one more worker may start.
/// - What: flag plus a free slot
/// - Dependencies: resolved
    static func canLaunch(enabled: Bool?, maxParallel: Int, runningWorkers: Int) -> Bool {
        resolved(enabled: enabled) && runningWorkers < max(1, maxParallel)
    }
}
