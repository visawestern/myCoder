import Foundation

/// Process quit can wait on one decision even while multiple windows are generating.
struct ApplicationQuitGate {
    enum Request: Equatable {
        case immediate
        case existingConfirmation
        case confirm(UUID)
    }

    private var pending: UUID?

    var awaitsConfirmation: Bool { pending != nil }

    /// - Input: generation snapshots from every live window owner.
    /// - Output: whether any window still has live generation.
    /// - What: does not use the focused or most recently mounted window as a proxy.
    /// - Dependencies: Array.
    static func hasLiveGeneration(windowActivity: [Bool]) -> Bool {
        windowActivity.contains(true)
    }

    /// - Input: whether the captured application state requires confirmation.
    /// - Output: immediate exit, existing modal decision, or a new isolated attempt.
    /// - What: reserves one in-flight confirmation before scheduling the sheet.
    /// - Dependencies: UUID.
    mutating func request(needsConfirmation: Bool) -> Request {
        guard pending == nil else { return .existingConfirmation }
        guard needsConfirmation else { return .immediate }
        let token = UUID()
        pending = token
        return .confirm(token)
    }

    /// - Input: token attached to a sheet reply.
    /// - Output: true only for the current confirmation's first reply.
    /// - What: stale or duplicate sheet completions cannot apply another user's action.
    /// - Dependencies: UUID.
    mutating func consume(_ token: UUID) -> Bool {
        guard pending == token else { return false }
        pending = nil
        return true
    }
}
