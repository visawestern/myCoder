import Foundation

/// Scene-owned readiness for passive sidebar reads during the initial local
/// hydration. Default open: ordinary refreshes and isolated fixtures do not
/// wait for process startup or any remote service.
@MainActor
package final class LocalSidebarStartupReadGate {
    private var pending = false
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]

    package init() {}

    package var waitingReadCount: Int { waiters.count }

    /// - Input: none.
    /// - Output: subsequent passive mounts will wait for local hydration.
    /// - What: marks startup synchronously, before the owning window can mount.
    /// - Dependencies: none.
    package func begin() {
        pending = true
    }

    /// - Input: explicit refresh flag.
    /// - Output: whether an ordinary sidebar fill must await local readiness.
    /// - What: force refreshes retain their existing immediate behavior.
    /// - Dependencies: pending.
    package func shouldWait(force: Bool) -> Bool {
        pending && !force
    }

    /// - Input: none.
    /// - Output: true on local readiness, false for a cancelled waiting request.
    /// - What: waits without loading data or holding up force refreshes.
    /// - Dependencies: task cancellation, waiters.
    package func waitUntilReady() async -> Bool {
        guard !Task.isCancelled else { return false }
        guard pending else { return true }
        let id = UUID()
        let ready: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                } else if !pending {
                    continuation.resume(returning: true)
                } else {
                    waiters[id] = continuation
                }
            }
        } onCancel: {
            _ = Task { @MainActor [weak self] in self?.cancel(id) }
        }
        return ready && !Task.isCancelled
    }

    /// - Input: the waiting request's identity.
    /// - Output: releases only the cancelled request.
    /// - What: does not cancel or complete the owning scene's hydration.
    /// - Dependencies: waiters.
    private func cancel(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(returning: false)
    }

    /// - Input: none.
    /// - Output: all pending passive fills may re-check their own caches.
    /// - What: opens the gate even when startup failed to seed a cache.
    /// - Dependencies: waiters.
    package func finish() {
        pending = false
        let released = Array(waiters.values)
        waiters.removeAll()
        for continuation in released {
            continuation.resume(returning: true)
        }
    }
}
