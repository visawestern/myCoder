/// Runs launch recovery once per app process owner. A task belonging to a
/// scene neither owns nor cancels recovery. Store the handle before any
/// callback runs so reentrant launch requests also join the same task.
@MainActor
package final class AppLaunchCoordinator {
    private var launch: Task<Void, Never>?

    package init() {}

    /// - Input: process recovery, initial scene hydration, opt-in launch reconnect.
    /// - Output: the shared launch task.
    /// - What: queue the existing launch steps in order; never repeat after completion.
    /// - Dependencies: main-actor Task, injected launch steps.
    @discardableResult
    package func startOnce(recover: @escaping @MainActor () -> Void,
                           hydrate: @escaping @MainActor () async -> Void,
                           reconnect: @escaping @MainActor () -> Void) -> Task<Void, Never> {
        if let launch { return launch }
        let task = Task {
            recover()
            await hydrate()
            reconnect()
        }
        launch = task
        return task
    }
}
