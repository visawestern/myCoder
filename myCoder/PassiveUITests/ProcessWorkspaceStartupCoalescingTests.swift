import Foundation
import Testing
import MyCoderUI

@MainActor
fileprivate final class ProcessContentLoadProbe {
    var events: [String] = []
    private(set) var connectionWaiter: CheckedContinuation<Void, Never>?
    var operationWasCancelled = false

    func connect() async {
        events.append("connect-start")
        await withCheckedContinuation { connectionWaiter = $0 }
        connectionWaiter = nil
        operationWasCancelled = Task.isCancelled
        events.append("connect-end")
    }

    func resumeConnection() {
        let waiter = connectionWaiter
        connectionWaiter = nil
        waiter?.resume()
    }
}

/// Production process coordinator and production operation ordering with
/// injected, fictional callbacks. No server, provider, profile or database.
@MainActor
@Suite("Ordinary workspace process content startup", .serialized, .timeLimit(.minutes(1)))
struct ProcessWorkspaceStartupCoalescingTests {
    @Test("Overlapping window mounts and cancelled observers share one operation sequence")
    func overlappingMountsAndCancellation() async throws {
        let coordinator = AppLaunchCoordinator()
        let probe = ProcessContentLoadProbe()
        let observer = Task { @MainActor in
            let first = coordinator.startWorkspaceLoad {
                await AppLaunchCoordinator.runWorkspaceContentLoad(
                    loadProviders: {
                        probe.events.append("providers")
                        // A reentrant mount can join but must not start a new load.
                        _ = coordinator.startWorkspaceLoad { probe.events.append("unexpected-reentrant") }
                    },
                    connect: { await probe.connect() },
                    loadSessions: { probe.events.append("sessions") },
                    loadModels: { probe.events.append("models") }
                )
            }
            await first.value
        }
        defer { probe.resumeConnection() }
        let deadline = ContinuousClock.now + .seconds(4)
        while probe.connectionWaiter == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(probe.connectionWaiter != nil)
        #expect(probe.events == ["providers", "connect-start"])

        // A separate ordinary mount while the first window is still probing.
        let second = coordinator.startWorkspaceLoad { probe.events.append("unexpected-second") }
        observer.cancel()
        probe.resumeConnection()
        await second.value
        await observer.value
        #expect(!probe.operationWasCancelled)
        #expect(Array(probe.events.prefix(3)) == ["providers", "connect-start", "connect-end"])
        #expect(probe.events.count == 5 && Set(probe.events.suffix(2)) == Set(["sessions", "models"]))

        // Void completion does not prove that a real connection succeeded.
        // A later request may run the same original retry path.
        let retry = coordinator.startWorkspaceLoad { probe.events.append("retry") }
        await retry.value
        #expect(probe.events.count == 6 && probe.events.last == "retry")
    }

    @Test("Ordinary workspace retries never restart process launch recovery")
    func recoverySeparateFromContentLoad() async {
        let coordinator = AppLaunchCoordinator()
        var recovery: [String] = []
        var contentLoads = 0
        let launch = coordinator.startOnce(
            recover: { recovery.append("recover") },
            hydrate: { recovery.append("hydrate") },
            reconnect: { recovery.append("reconnect") }
        )
        let firstContent = coordinator.startWorkspaceLoad { contentLoads += 1 }
        await firstContent.value
        await launch.value
        let retryContent = coordinator.startWorkspaceLoad { contentLoads += 1 }
        await retryContent.value
        let duplicateLaunch = coordinator.startOnce(
            recover: { recovery.append("unexpected-recover") },
            hydrate: { recovery.append("unexpected-hydrate") },
            reconnect: { recovery.append("unexpected-reconnect") }
        )
        await duplicateLaunch.value
        #expect(contentLoads == 2)
        #expect(recovery == ["recover", "hydrate", "reconnect"])
    }
}
