import Foundation
import Observation
import Synchronization

/// A one-shot interruption tied to the active waiting interval, not a future retry.
package final class RetryNowSignal: Sendable, Observable {
    private struct State: Sendable {
        var waits = 0
        var waitID: UUID?
        var accepted = false
        var requested = false
    }

    private let registrar = ObservationRegistrar()
    private let state = Mutex(State())

    package var isWaiting: Bool {
        registrar.access(self, keyPath: \.isWaiting)
        return state.withLock { $0.waits > 0 }
    }

    package var requestableWaitID: UUID? {
        registrar.access(self, keyPath: \.requestableWaitID)
        return state.withLock { $0.accepted ? nil : $0.waitID }
    }

    /// - Input: Whether the caller starts or ends a wait.
    /// - Output: Updated observable waiting interval.
    /// - What: Mint the button identity when the first wait begins and discard pending input when the last ends.
    /// - Dependencies: ObservationRegistrar, Mutex.
    package func setWaiting(_ active: Bool) {
        registrar.withMutation(of: self, keyPath: \.isWaiting) {
            registrar.withMutation(of: self, keyPath: \.requestableWaitID) {
                state.withLock { value in
                    if active {
                        if value.waits == 0 {
                            value.waitID = UUID()
                            value.accepted = value.requested
                        }
                        value.waits += 1
                    } else if value.waits > 0 {
                        value.waits -= 1
                        if value.waits == 0 { value = State() }
                    }
                }
            }
        }
    }

    package init() {}

    /// - Input: The identity captured by the rendered retry button.
    /// - Output: At most one pending interruption for that interval.
    /// - What: Reject repeated clicks and stale callbacks after cancellation or a new wait.
    /// - Dependencies: ObservationRegistrar, Mutex.
    @discardableResult
    package func request(inWait waitID: UUID) -> Bool {
        registrar.withMutation(of: self, keyPath: \.requestableWaitID) {
            state.withLock { value in
                guard value.waitID == waitID, !value.accepted else { return false }
                value.accepted = true
                value.requested = true
                return true
            }
        }
    }

    /// - Input: None.
    /// - Output: A programmatic retry request; this is not the button entry point.
    /// - What: Let existing service callers queue a request before polling begins.
    /// - Dependencies: ObservationRegistrar, Mutex.
    package func request() {
        registrar.withMutation(of: self, keyPath: \.requestableWaitID) {
            state.withLock { value in
                if value.waitID != nil {
                    guard !value.accepted else { return }
                    value.accepted = true
                }
                value.requested = true
            }
        }
    }

    /// - Input: None.
    /// - Output: True for a pending interruption, clearing it exactly once.
    /// - What: Keep the interval's acceptance latch after polling consumes the request.
    /// - Dependencies: Mutex.
    package func consume() -> Bool {
        state.withLock { value in
            let requested = value.requested
            value.requested = false
            return requested
        }
    }
}
