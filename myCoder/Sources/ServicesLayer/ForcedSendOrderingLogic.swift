import Foundation

import MyCoderCore
import MyCoderStorage
/// The force-send sequence for one queued message.
///
/// Two orders matter here:
/// 1. the user bubble is shown BEFORE the old turn is dealt with. Waiting
///    first left the feed unchanged for as long as the old turn kept
///    streaming; the send looked lost, users re-sent it, and the database
///    ended up with two user messages for one forced turn;
/// 2. the old turn is ABORTED, not awaited. A user pressing send on a queued
///    message replaces that answer — waiting for the previous turn let both
///    run in parallel and both write into the same chat (owner report
///    2026-12-03). The abort is a cancellation request followed by a bounded
///    wait so the turn can release its resources; a hung turn never blocks
///    the forced send indefinitely.
package enum ForcedSendOrderingLogic {

    /// Bounded wait for the aborted turn to unwind.
    package static let abortGrace: Duration = .seconds(5)

    /// - Input: saved target, exact actively observed owners, and whether any work is active.
    /// - Output: whether force-send may replace the same owner's work (or start while idle).
    /// - What: never reinterpret an unknown or foreign active owner as the selected target.
    /// - Dependencies: UTF-8 identity.
    package static func canInterruptSavedChat(target: String, observedOwners: [String], hasActiveWork: Bool) -> Bool {
        !target.isEmpty && !target.utf8.contains(0)
            && observedOwners.allSatisfy { $0.utf8.elementsEqual(target.utf8) }
            && (!hasActiveWork || !observedOwners.isEmpty)
    }

    /// Runs the sequence in the only correct order and returns the bubble id.
    /// Stays on the main actor: every step touches view/app state.
    /// Every step is injected so the order is testable without a live view.
    @discardableResult
    /// - Input: `showUserMessage` — @MainActor () async -> String?, `abortPreviousTurn` — @MainActor () async -> Void, `send` — @MainActor (String?) async -> Void
    /// - Output: String?
    /// - What: Runs the sequence in the only correct order and returns the bubble id. Stays on the main actor: every step touches view/app state. Every step is injected so the order is testable without a live view.
    /// - Dependencies: нет
    package static func run(showUserMessage: @MainActor () async -> String?,
                    abortPreviousTurn: @MainActor () async -> Void,
                    send: @MainActor (String?) async -> Void) async -> String? {
        // MainActor по контракту вызова: forceSendQueued — @MainActor.
        let bubbleID = await showUserMessage()
        await abortPreviousTurn()
        guard !Task.isCancelled else { return bubbleID }
        await send(bubbleID)
        return bubbleID
    }

    /// Abort one task: request cancellation, then wait for it to unwind with
    /// a BOUND. A turn that ignores cancellation (a model request without
    /// checkpoints) must never hold the forced send — the wait is raced
    /// against `abortGrace`, and the send continues after the grace even if
    /// the old turn is still unwinding in the background.
    ///
    /// A task group cannot express that race: `withTaskGroup` only returns
    /// when EVERY child finished, so the "unwind" child would pin the group to
    /// the hung turn (live failure: 306 s instead of 5 s). The wait is
    /// therefore a plain sleep, and the unwinding child is left unstructured
    /// on purpose.
    /// - Input: `task` — Task<Void, Never>?, `grace` — Duration
    /// - Output: нет
    /// - What: Abort one task: request cancellation, then wait for it to unwind with a BOUND. A turn that ignores cancellation (a model request without checkpoints) must never hold the forced send — the wait is raced against `abortGrace`, and the send continues after the grace even if the old turn is still unwinding in the background.
    /// - Dependencies: `Duration`, `UInt64`
    package static func abort(_ task: Task<Void, Never>?, grace: Duration = abortGrace) async {
        guard let task else { return }
        task.cancel()
        let graceNanos = UInt64(grace.components.seconds) * 1_000_000_000
            + UInt64(grace.components.attoseconds / 1_000_000_000)
        let unwinding = Task { _ = await task.value }
        try? await Task.sleep(nanoseconds: graceNanos)
        unwinding.cancel()
    }
}
