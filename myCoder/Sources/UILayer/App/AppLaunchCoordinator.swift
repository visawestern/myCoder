/// Runs launch recovery once per app process owner. A task belonging to a
/// scene neither owns nor cancels recovery. Store the handle before any
/// callback runs so reentrant launch requests also join the same task.
@MainActor
package final class AppLaunchCoordinator {
    private var launch: Task<Void, Never>?
    private var workspaceLoad: Task<Void, Never>?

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

    /// - Input: the existing ordinary workspace content load.
    /// - Output: a process-owned task shared by overlapping scene mounts.
    /// - What: a scene observer cannot cancel the job. Completion clears
    ///   the slot for a later retry; Void does not prove provider readiness.
    /// - Dependencies: main-actor Task and the captured load callback.
    @discardableResult
    package func startWorkspaceLoad(load: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        if let workspaceLoad { return workspaceLoad }
        let task = Task {
            defer { self.workspaceLoad = nil }
            await load()
        }
        workspaceLoad = task
        return task
    }

    /// - Input: existing provider load, opt-in connect, local sessions and opted-in models loads.
    /// - Output: none.
    /// - What: keeps the former ContentView sequence exactly: providers,
    ///   awaited connection, then the two existing independent child tasks.
    /// - Dependencies: supplied main-actor callbacks.
    package static func runWorkspaceContentLoad(
        loadProviders: @MainActor () -> Void,
        connect: @MainActor () async -> Void,
        loadSessions: @escaping @MainActor @Sendable () async -> Void,
        loadModels: @escaping @MainActor @Sendable () async -> Void
    ) async {
        loadProviders()
        await connect()
        async let sessions: () = loadSessions()
        async let models: () = loadModels()
        await sessions
        await models
    }
}
