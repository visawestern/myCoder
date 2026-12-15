import Foundation

/// Thread-safe mutable box for tests that must capture state inside
/// `@Sendable` / concurrently-executing closures.
///
/// Swift 6 rejects mutation of captured `var` from `@Sendable` closures.
/// A `SendableBox` lets a test keep ONE immutable capture while mutating
/// only its lock-protected contents. This type lives in tests only.
package final class SendableBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T

    package init(_ value: T) {
        self.stored = value
    }

    /// Current value.
    package var value: T {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    /// Replace the value.
    package func set(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        stored = value
    }

    /// Mutate in place under the lock.
    package func mutate(_ body: (inout T) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        body(&stored)
    }

    /// Atomically read-modify-write and return the new value.
    @discardableResult
    package func update<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&stored)
    }
}
