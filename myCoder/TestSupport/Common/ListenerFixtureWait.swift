/// Monotonic polling for tests that observe a real listener asynchronously.
package enum ListenerFixtureWait {
    /// Samples once after the last wake: a test task can be resumed after its
    /// deadline even when the listener reported its port before that deadline.
    /// An absent result never schedules another wait once the budget expires.
    package static func first<Value, Timer: Clock>(
        _ clock: Timer,
        timeout: Duration,
        isolation: isolated (any Actor)? = #isolation,
        read: () -> Value?
    ) async throws -> Value? where Timer.Duration == Duration {
        let deadline = clock.now.advanced(by: timeout)
        while true {
            try Task.checkCancellation()
            if let value = read() { return value }
            let now = clock.now
            guard now < deadline else { return nil }
            try await clock.sleep(
                until: min(now.advanced(by: .milliseconds(20)), deadline), tolerance: nil
            )
        }
    }
}
