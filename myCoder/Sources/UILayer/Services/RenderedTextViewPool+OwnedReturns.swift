import Foundation
import MyCoderServices

/// Weak native fragments include every mounted block of a message, even if
/// the lazy shell has temporarily left the document. A late return must wait
/// for the last fragment before dropping the scene's derived message.
@MainActor
final class PassiveTextPoolLiveFragments {
    private struct Fragment {
        weak var view: PathClickTextView?
        let authorization: PassiveTextPoolSceneReturnAuthorization
        var returned: PassiveTextPoolRowReceipt?
    }

    private var mounted: [ObjectIdentifier: Fragment] = [:]

    /// - Input: actual scoped native text mount.
    /// - Output: a single weak registration.
    /// - What: a pooled view loses any previous return witness on remount.
    /// - Dependencies: current scene lease.
    func begin(_ view: PathClickTextView, authorization: PassiveTextPoolSceneReturnAuthorization) {
        if mounted.count >= 512 { mounted = mounted.filter { $0.value.view != nil } }
        mounted[ObjectIdentifier(view)] = Fragment(view: view, authorization: authorization)
    }

    /// - Input: native renderer's completed removal of its actual child.
    /// - Output: receipt associated with that exact mount for one enqueue.
    /// - What: reject attached, missing and foreign mounts.
    /// - Dependencies: current AppKit hierarchy and weak scene lease.
    func retire(_ view: PathClickTextView) {
        let key = ObjectIdentifier(view)
        guard let fragment = mounted[key], fragment.view === view,
              view.window == nil, view.superview == nil, let pool = view.renderPool,
              let receipt = view.renderPoolRowReceipt, let authorization = view.renderPoolReturnAuthorization,
              receipt.display.windowID == authorization.ownerID, view.renderPoolOwnerID == authorization.ownerID,
              fragment.authorization.isAuthorized(for: pool, matching: authorization) else { return }
        mounted[key]?.returned = receipt
    }

    /// - Input: view and optional lease of the immediate pool return.
    /// - Output: one exact detached native receipt, if witnessed.
    /// - What: direct enqueue calls cannot mint an idle-release receipt.
    /// - Dependencies: current and originating lease, exact receipt.
    func take(_ view: PathClickTextView, authorization: PassiveTextPoolSceneReturnAuthorization?)
        -> PassiveTextPoolRowReceipt? {
        let id = ObjectIdentifier(view)
        guard let fragment = mounted[id], fragment.view === view,
              view.superview == nil, view.window == nil else { return nil }
        mounted.removeValue(forKey: id)
        guard let authorization, let pool = view.renderPool,
              fragment.authorization.isAuthorized(for: pool, matching: authorization),
              let receipt = fragment.returned, receipt == view.renderPoolRowReceipt else { return nil }
        return receipt
    }

    /// - Input: a detached message's exact chat and scene.
    /// - Output: whether any native fragment still uses its derived cache.
    /// - What: generations share a scene store, so protect siblings across them.
    /// - Dependencies: weak view references and byte-exact cache identity.
    func hasLiveSibling(_ receipt: PassiveTextPoolRowReceipt) -> Bool {
        mounted.values.contains { fragment in
            guard let row = fragment.view?.renderPoolRowReceipt else { return false }
            return row.display.windowID == receipt.display.windowID
                && row.display.chatID.utf8.elementsEqual(receipt.display.chatID.utf8)
                && row.messageID.utf8.elementsEqual(receipt.messageID.utf8)
        }
    }
}

extension PathClickTextView {
    /// - Input: new native mount with the scene renderer.
    /// - Output: weak live registration.
    /// - What: unscoped views preserve ordinary reuse behavior.
    /// - Dependencies: renderer pool and lease.
    func beginPoolMount() {
        guard let pool = renderPool, let authorization = renderPoolReturnAuthorization,
              authorization.ownerID == renderPoolOwnerID, authorization.isAuthorized(for: pool) else { return }
        pool.liveFragments.begin(self, authorization: authorization)
    }

    /// - Input: the renderer's physically detached view.
    /// - Output: one pending native witness.
    /// - What: only the renderer calls this during native dismantle.
    /// - Dependencies: pool weak registry.
    func retirePoolMountForNativeReturn() {
        retireBrowserFileMenuOrigin()
        renderPool?.liveFragments.retire(self)
    }

    /// - Input: pool and scene receiving a detached native view.
    /// - Output: exact pending witness, consumed once.
    /// - What: never transfers evidence between pools.
    /// - Dependencies: native mount tracking.
    func takeNativePoolReturnReceipt(pool: RenderedTextViewPool, authorization: PassiveTextPoolSceneReturnAuthorization?)
        -> PassiveTextPoolRowReceipt? {
        guard renderPool === pool else { return nil }
        return pool.liveFragments.take(self, authorization: authorization)
    }
}

/// One late-return observer per scene. Expiry and replacement invalidate
/// already-scheduled callbacks as well as future pool events.
@MainActor
final class PassiveTextPoolScopedReturnObservations {
    private struct Observation {
        let id: UUID
        let display: ChatTurnDisplayPolicy.Owner
        let ids: Set<Data>
        let authorization: PassiveTextPoolSceneReturnAuthorization
        let expiresAt: ContinuousClock.Instant
        let onReturn: @MainActor (PassiveTextPoolRowReceipt) -> Void
        let expiry: Task<Void, Never>
    }

    private var observers: [UUID: Observation] = [:]

    /// - Input: a previously validated display, scope and deadline.
    /// - Output: cancellation token scoped to that exact registration.
    /// - What: expire once, even when SwiftUI never asks to dismantle a row.
    /// - Dependencies: monotonic clock and one per-scene task.
    func install(display: ChatTurnDisplayPolicy.Owner, ids: Set<String>,
                 authorization: PassiveTextPoolSceneReturnAuthorization, expiresAt: ContinuousClock.Instant,
                 onReturn: @escaping @MainActor (PassiveTextPoolRowReceipt) -> Void) -> UUID {
        let id = UUID(), owner = display.windowID
        cancel(ownerID: owner)
        let expiry = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: expiresAt, clock: .continuous) }
            catch { return }
            self?.cancel(ownerID: owner, observationID: id)
        }
        observers[owner] = Observation(id: id, display: display, ids: Set(ids.map { Data($0.utf8) }),
            authorization: authorization, expiresAt: expiresAt, onReturn: onReturn, expiry: expiry)
        return id
    }

    /// - Input: actual detached native receipt added to its originating pool.
    /// - Output: one deferred callback if still authorized and still cached.
    /// - What: avoid re-entering an in-progress native retirement or update.
    /// - Dependencies: immutable token, weak pool, exact message and lease.
    func noteReturn(_ receipt: PassiveTextPoolRowReceipt, pool: RenderedTextViewPool,
                    authorization: PassiveTextPoolSceneReturnAuthorization) {
        let owner = receipt.display.windowID
        guard let observation = observers[owner], observation.display == receipt.display,
              observation.display.chatID.utf8.elementsEqual(receipt.display.chatID.utf8),
              observation.ids.contains(Data(receipt.messageID.utf8)), ContinuousClock.now < observation.expiresAt,
              observation.authorization.isAuthorized(for: pool, matching: authorization) else { return }
        let id = observation.id
        Task { @MainActor [weak self, weak pool] in
            guard let pool, let current = self?.observers[owner], current.id == id,
                  ContinuousClock.now < current.expiresAt, current.authorization.isAuthorized(for: pool),
                  pool.occupancy(receipt: receipt) > 0 else { return }
            current.onReturn(receipt)
        }
    }

    /// - Input: retiring scene or exact cancellation token.
    /// - Output: remove the matching observer only.
    /// - What: an older subscription cannot cancel a replacement.
    /// - Dependencies: owner identity and token.
    func cancel(ownerID: UUID, observationID: UUID? = nil) {
        guard observationID == nil || observers[ownerID]?.id == observationID else { return }
        observers.removeValue(forKey: ownerID)?.expiry.cancel()
    }

    /// - Input: pool reset.
    /// - Output: discard all outstanding callbacks.
    /// - What: wake and finish all outstanding deadline tasks.
    /// - Dependencies: owner registrations.
    func cancelAll() {
        for observer in observers.values { observer.expiry.cancel() }
        observers.removeAll()
    }
}

extension RenderedTextViewPool {
    /// - Input: committed hidden rows, native deadline and originating lease.
    /// - Output: exact cancellation receipt, or nil when stale.
    /// - What: confine late-return handling to a single scene and display.
    /// - Dependencies: monotonic clock, pool and lease.
    func observeScopedDetachedReturns(display: ChatTurnDisplayPolicy.Owner, authorizedMessageIDs: Set<String>,
                                      authorization: PassiveTextPoolSceneReturnAuthorization,
                                      expiresAt: ContinuousClock.Instant,
                                      onReturn: @escaping @MainActor (PassiveTextPoolRowReceipt) -> Void) -> UUID? {
        guard authorization.ownerID == display.windowID, authorization.isAuthorized(for: self),
              !display.chatID.isEmpty, !authorizedMessageIDs.isEmpty, !authorizedMessageIDs.contains(""),
              expiresAt > ContinuousClock.now else { return nil }
        return scopedReturns.install(display: display, ids: authorizedMessageIDs, authorization: authorization,
                                     expiresAt: expiresAt, onReturn: onReturn)
    }

    /// - Input: owner and exact observation ID.
    /// - Output: remove the corresponding callback if still current.
    /// - What: retire stale observations when leaving passive playback.
    /// - Dependencies: main-actor subscription table.
    func cancelScopedDetachedReturns(ownerID: UUID, observationID: UUID) {
        scopedReturns.cancel(ownerID: ownerID, observationID: observationID)
    }
}
