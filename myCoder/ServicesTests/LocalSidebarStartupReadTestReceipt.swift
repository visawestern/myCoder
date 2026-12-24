import Testing

/// Test-owned completion receipt. Polling a MainActor value with a monotonic
/// deadline does not join a request whose continuation was never resumed.
@MainActor
final class LocalSidebarStartupReadTestReceipt {
    enum Outcome: Equatable {
        case cached
        case readOwner
        case cancelled
        case unexpected(String)
    }

    var outcome: Outcome?

    /// A false readiness result must be caused by this request's cancellation,
    /// not confused with a successful skip of an already cached tree.
    func recordReadiness(_ ready: Bool) -> Bool {
        if !ready {
            outcome = Task.isCancelled ? .cancelled : .unexpected("Readiness returned false without cancellation")
            return false
        }
        if Task.isCancelled {
            outcome = .unexpected("Readiness returned true after cancellation")
            return false
        }
        return true
    }

    func requireOutcome(_ context: String) async throws -> Outcome {
        let deadline = ContinuousClock.now + .seconds(5)
        while outcome == nil && ContinuousClock.now < deadline {
            try Task.checkCancellation()
            await Task.yield()
        }
        return try #require(outcome, Comment(rawValue: "No completion receipt within 5 seconds: \(context)"))
    }
}
