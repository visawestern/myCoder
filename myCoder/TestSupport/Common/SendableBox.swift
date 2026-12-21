import Synchronization

/// Thread-safe mutable box for tests that capture values in concurrent closures.
/// A lock protects the slot, not an object returned from it: T must be Sendable
/// so a snapshot cannot give another actor an unsafe reference.
package final class SendableBox<T: Sendable>: Sendable {
    private let stored: Mutex<T>

    package init(_ value: T) {
        stored = Mutex(value)
    }

    /// Current value.
    package var value: T { stored.withLock { $0 } }

    /// Replace the value.
    package func set(_ value: T) {
        stored.withLock { $0 = value }
    }

    /// Mutate in place under the lock.
    package func mutate(_ body: (inout T) -> Void) {
        stored.withLock { body(&$0) }
    }

    /// Atomically read-modify-write and return the new value.
    @discardableResult
    package func update<R>(_ body: (inout T) -> R) -> R {
        stored.withLock { body(&$0) }
    }
}
