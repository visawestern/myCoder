import Foundation

/// Process quit can wait on one decision even while multiple windows are generating.
struct ApplicationQuitGate {
    enum Request: Equatable {
        case immediate
        case existingConfirmation
        case confirm(UUID)
    }

    private enum Reservation {
        case confirming(UUID)
        case replying(UUID)
    }

    private var reservation: Reservation?

    var hasPendingDecision: Bool { reservation != nil }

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
        guard reservation == nil else { return .existingConfirmation }
        guard needsConfirmation else { return .immediate }
        let token = UUID()
        reservation = .confirming(token)
        return .confirm(token)
    }

    /// - Input: token attached to a sheet reply.
    /// - Output: true only for the current confirmation's first reply.
    /// - What: accepts it once without releasing the gate during synchronous effects.
    /// - Dependencies: Reservation, UUID.
    mutating func beginReply(_ token: UUID) -> Bool {
        guard case .confirming(let current) = reservation, current == token else { return false }
        reservation = .replying(token)
        return true
    }

    /// - Input: the token whose effects and AppKit reply have returned.
    /// - Output: true only when releasing that same in-progress reply.
    /// - What: stale or duplicate completions cannot release a new confirmation.
    /// - Dependencies: Reservation, UUID.
    @discardableResult
    mutating func finishReply(_ token: UUID) -> Bool {
        guard case .replying(let current) = reservation, current == token else { return false }
        reservation = nil
        return true
    }
}
