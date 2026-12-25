import CoreGraphics
import Foundation
import Testing
@testable import MyCoderServices

/// Composes the existing exact physical-bottom predicate with the new
/// passive cache eligibility policy. Synthetic geometry and clock instants
/// only: no scroll monitor, native window, AppState, timer or cache action.
/// This is NOT evidence that the ordinary chat has been wired to the policy.
@Suite("Passive render cache physical-bottom contract")
struct ChatTurnDisplayBottomContractTests {
    private typealias Policy = ChatTurnDisplayPolicy

    private let owner = Policy.Owner(
        windowID: UUID(), chatID: "fixture-chat", displayGeneration: UUID()
    )

    private func projection(for owner: Policy.Owner) -> Policy.Projection {
        let rows = (1...12).flatMap { number in
            [
                Policy.Row(id: "u\(number)", kind: .user(.complete)),
                Policy.Row(id: "a\(number)", kind: .response),
            ]
        }
        return Policy.project(
            rows: rows, owner: owner, contiguousRowsConfirmed: true,
            earlierRowsPossible: false, newerRowsPossible: false
        )
    }

    private func release(
        _ receipt: Policy.RenderedCacheReceipt,
        using projection: Policy.Projection,
        now: ContinuousClock.Instant,
        offsetY: CGFloat,
        maxOffsetY: CGFloat,
        backingScale: CGFloat,
        currentOwner: Policy.Owner? = nil,
        seeking: Bool = false,
        protection: Set<Policy.Protection> = []
    ) -> Bool {
        // Deliberately evaluate the same *live geometry* predicate used by
        // the chat, not the potentially stale follow-tail latch.
        let physicalBottom = ChatScrollLogic.isAtPhysicalBottom(
            offsetY: offsetY, maxOffsetY: maxOffsetY, backingScale: backingScale
        )
        return Policy.mayReleaseRenderedCache(
            receipt, from: projection, currentOwner: currentOwner ?? owner,
            confirmedBottom: physicalBottom, searchingOrSeeking: seeking,
            currentProtection: protection, now: now
        )
    }

    @Test("300 seconds PLUS actual bottom; one physical pixel up is denied",
          arguments: [1, 2])
    func actualBottomAndElapsedAccess(scale: Int) {
        let backingScale = CGFloat(scale)
        let pixel = 1 / backingScale
        let originalBottom: CGFloat = 1000
        let projection = self.projection(for: owner)
        #expect(projection.olderUnprotectedRequestIDs == ["u1", "u2"])
        let t0 = ContinuousClock.now
        let receipt = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        let t299 = t0.advanced(by: .seconds(299))
        let t300 = t0.advanced(by: .seconds(300))

        #expect(!release(receipt, using: projection, now: t299,
                         offsetY: originalBottom, maxOffsetY: originalBottom, backingScale: backingScale))
        #expect(!release(receipt, using: projection, now: t300,
                         offsetY: originalBottom - pixel, maxOffsetY: originalBottom, backingScale: backingScale))
        #expect(!release(receipt, using: projection, now: t300,
                         offsetY: originalBottom - 2 * pixel, maxOffsetY: originalBottom, backingScale: backingScale))
        #expect(release(receipt, using: projection, now: t300,
                        offsetY: originalBottom, maxOffsetY: originalBottom, backingScale: backingScale))
        // The existing gate tolerates *less* than a physical pixel of
        // quantization noise, not a complete pixel of user movement.
        #expect(release(receipt, using: projection, now: t300,
                        offsetY: originalBottom - pixel / 2, maxOffsetY: originalBottom, backingScale: backingScale))

        // A late measurement after content height grows is no longer bottom
        // even if the reader had previously been following the old tail.
        let grownBottom = originalBottom + 80
        let t301 = t0.advanced(by: .seconds(301))
        #expect(!release(receipt, using: projection, now: t301,
                         offsetY: originalBottom, maxOffsetY: grownBottom, backingScale: backingScale))
        #expect(release(receipt, using: projection, now: t301,
                        offsetY: grownBottom, maxOffsetY: grownBottom, backingScale: backingScale))
        #expect(!release(receipt, using: projection, now: t301,
                         offsetY: grownBottom - pixel, maxOffsetY: grownBottom, backingScale: backingScale))
    }

    @Test("Reread, visibility, search and old-owner receipt override elapsed time at bottom",
          arguments: [1, 2])
    func actualBottomDoesNotEraseNewAccessOrOwnership(scale: Int) {
        let backingScale = CGFloat(scale)
        let pixel = 1 / backingScale
        let bottom: CGFloat = 1000
        let projection = self.projection(for: owner)
        let t0 = ContinuousClock.now
        let original = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1", lastViewedAt: t0)
        let reread = Policy.RenderedCacheReceipt(owner: owner, userAnchorID: "u1",
                                                 lastViewedAt: t0.advanced(by: .seconds(250)))
        let t300 = t0.advanced(by: .seconds(300))
        let t550 = t0.advanced(by: .seconds(550))

        // Counterfactual without a reread: the old receipt alone is eligible.
        // The caller must supply the newer whole-turn receipt after reaccess.
        #expect(release(original, using: projection, now: t300,
                        offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale))
        #expect(!release(reread, using: projection, now: t300,
                         offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale))
        #expect(!release(reread, using: projection, now: t550,
                         offsetY: bottom - pixel, maxOffsetY: bottom, backingScale: backingScale))
        #expect(release(reread, using: projection, now: t550,
                        offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale))
        #expect(!release(reread, using: projection, now: t550,
                         offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale, seeking: true))
        for protection in [Policy.Protection.visible, .active, .pinned] {
            #expect(!release(reread, using: projection, now: t550,
                             offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale,
                             protection: [protection]))
        }

        let returnedOwner = Policy.Owner(windowID: owner.windowID, chatID: owner.chatID,
                                         displayGeneration: UUID())
        let returnedProjection = self.projection(for: returnedOwner)
        #expect(!release(reread, using: returnedProjection, now: t550,
                         offsetY: bottom, maxOffsetY: bottom, backingScale: backingScale,
                         currentOwner: returnedOwner))
    }
}
