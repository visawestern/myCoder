#if DEBUG
import AppKit
import Foundation
import MyCoderServices

/// Bounded, scene-local observations. Never own a text view, a scene, a
/// message, the mounted ChatPanelView or a lease during the five-minute wait.
@MainActor
final class PassiveLazyRehideEvidence {
    private struct Witness {
        weak var view: PathClickTextView?
        let receipt: PassiveTextPoolRowReceipt
    }

    private weak var runtime: PassiveLazyStructuralPanelRuntime?
    private weak var scene: WorkspaceRenderedRowsPresentation?
    private weak var pool: RenderedTextViewPool?
    private let owner: ChatTurnDisplayPolicy.Owner
    private let due: ContinuousClock.Instant
    private let sampleID = UUID().uuidString.prefix(8)
    private let witnesses: [Witness]
    private let candidates: Set<String>
    private var removed = Set<String>()
    private var restored = Set<String>()
    private var released = 0
    private var derived = 0
    private var timer: Task<Void, Never>?

    init?(runtime: PassiveLazyStructuralPanelRuntime, scene: WorkspaceRenderedRowsPresentation,
          pool: RenderedTextViewPool, due: ContinuousClock.Instant, leaves: [PathClickTextView]) {
        guard let publication = runtime.acknowledged, let initial = runtime.candidate?.window,
              runtime.idleDeadline.armed?.ticket.due == due,
              publication.scope.owner.windowID == scene.ownerID else { return nil }
        self.runtime = runtime
        self.scene = scene
        self.pool = pool
        self.due = due
        let display = publication.scope.owner
        owner = display
        candidates = Set(publication.displayedIDs).subtracting(initial.presentedIDs)
        witnesses = leaves.compactMap { view in
            guard view.renderPool === pool, let receipt = view.renderPoolRowReceipt,
                  receipt.display == display, receipt.display.chatID.utf8.elementsEqual(display.chatID.utf8),
                  publication.displayedIDs.contains(receipt.messageID) else { return nil }
            return Witness(view: view, receipt: receipt)
        }
        sample("arm")
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(until: due - .seconds(1), clock: .continuous) }
            catch { return }
            guard let self, self.runtime?.idleDeadline.armed?.ticket.due == due else { return }
            self.sample("beforeDeadline")
        }
    }

    deinit { timer?.cancel() }

    /// - Input: exact accepted native release, including later returns.
    /// - Output: synchronous counters and delayed weak lifetime evidence.
    /// - What: sample after AppKit unwinds, without polling or mutating the feed.
    /// - Dependencies: current display ownership and the one-shot native receipt.
    func finish(_ release: PassiveLazyIdleDerivativeRelease, counts: PassiveLazyIdleDerivativeRelease.Counts?) {
        guard release.publication.scope.owner == owner else { return }
        removed = Set(release.removedIDs)
        guard let counts else {
            sample("releaseDenied")
            return
        }
        released += counts.nativeViews
        derived += counts.derivedRows
        sample("release")
        timer?.cancel()
        timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            self?.sample("afterARC")
        }
    }

    /// - Input: newly updated native leaf for a formerly retired message.
    /// - Output: one sample per actually reconstructed native row.
    /// - What: confirm the new instance is attached and populated.
    /// - Dependencies: same scene, exact row and weak old identity.
    func noteRestore(_ view: PathClickTextView) {
        guard !removed.isEmpty, let receipt = view.renderPoolRowReceipt, receipt.display == owner,
              removed.contains(receipt.messageID), !restored.contains(receipt.messageID) else { return }
        Task { @MainActor [weak self, weak view] in
            guard let self, let view, view.window != nil, view.renderPoolRowReceipt == receipt,
                  view.textStorage?.length ?? 0 > 0,
                  self.witnesses.contains(where: { $0.receipt == receipt && $0.view == nil }),
                  self.restored.insert(receipt.messageID).inserted else { return }
            self.sample("restored")
        }
    }

    /// - Input: a real arm, pre-deadline sample, wake, release or remount.
    /// - Output: anonymous counters and monotonic offset relative to expiry.
    /// - What: distinguish real ARC from a logical prefix and pool removal.
    /// - Dependencies: weak window-owned objects only. Bytes count UTF-8 text.
    func sample(_ phase: String, matchingDeadline: ContinuousClock.Instant? = nil) {
        guard matchingDeadline == nil || matchingDeadline == due,
              let scene, let pool, let runtime, let publication = runtime.acknowledged,
              publication.scope.owner == owner else { return }
        let now = ContinuousClock.now
        let ids = removed.isEmpty ? candidates : removed
        let targeted = witnesses.filter { ids.contains($0.receipt.messageID) }
        let kept = witnesses.filter { !ids.contains($0.receipt.messageID) && $0.view?.window != nil }.count
        let rows = scene.store.occupancy(sessionID: owner.chatID)
        let cached = ids.reduce(0) { $0 + pool.occupancy(receipt: .init(display: owner, messageID: $1)) }
        let line = "[P01] id=\(sampleID) phase=\(phase) dueOffset=\(due.duration(to: now))"
            + " raw=\(publication.rawIDs.count) displayed=\(publication.displayedIDs.count)"
            + " targets=\(ids.count) weak=\(targeted.count) gone=\(targeted.filter { $0.view == nil }.count)"
            + " retainedMounted=\(kept) pooledTargets=\(cached) nativeReleased=\(released)"
            + " derivedReleased=\(derived) rows=\(rows.rows) utf8Bytes=\(rows.displayTextUTF8Bytes)"
            + " restored=\(restored.count)\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
}

extension ChatPanelView {
    /// - Input: real monotonic deadline after native arm.
    /// - Output: optional per-scene diagnostics.
    /// - What: only the debug QA process requests snapshots.
    /// - Dependencies: actual panel pool and scene store.
    func beginLazyIdleEvidence(deadline: ContinuousClock.Instant) {
        guard ProcessInfo.processInfo.environment["MYCODER_QA_INLINE_STATS"] == "1",
              let pool = passiveStructuralUIServices?.textViewPool,
              let scene = workspaceRenderedRows else { return }
        let owned = passiveLazyPrepend.registry.ownedText
        owned.evidence = PassiveLazyRehideEvidence(runtime: passiveLazyStructural, scene: scene, pool: pool,
                                                  due: deadline, leaves: owned.diagnosticLeaves)
    }

}
#endif
