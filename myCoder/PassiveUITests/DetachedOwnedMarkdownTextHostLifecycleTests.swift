import AppKit
import Foundation
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Diagnostic only: actual detached native shell ownership, not a visible
/// SwiftUI/window lifecycle or proof of the original Objective-C warning.
@MainActor
@Suite("Detached owned markdown shell lifetime", .serialized, .timeLimit(.minutes(1)))
struct DetachedOwnedMarkdownTextHostLifecycleTests {
    @MainActor private final class WeakWitness {
        weak var host: PassiveOwnedMarkdownTextHost?
        weak var first: PathClickTextView?
        weak var second: PathClickTextView?
        weak var menu: FileOpenMenuCoordinator?

        // Report only a Boolean to Swift Testing, never strong native references.
        var allReleased: Bool { host == nil && first == nil && second == nil && menu == nil }
    }

    private struct Cycle {
        let witness: WeakWitness
        let pool: RenderedTextViewPool
        let lease: PassiveTextPoolSceneLease
        let runtime: PassiveLazyPrependRuntime
        let ledger: PassiveChatRemountLedger
        let authority: PassiveLazyOwnedTextPublication
    }

    private enum FixtureError: Error { case initialBindFailed, freshBindFailed }

    @Test("Detached actual shell binds, rejects stale rebinding, replaces and dismantles both native leaves")
    func detachedBindRebindDismantle() async throws {
        for _ in 0..<8 {
            let cycle = try autoreleasepool { try detachedCycle() }
            let deadline = ContinuousClock.now + .seconds(4)
            while !cycle.witness.allReleased, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            let released = cycle.witness.allReleased
            #expect(released, "Shell, both native leaves and menu must deallocate while owner stays alive")
            #expect(cycle.pool.occupancy.views == 0)
            withExtendedLifetime(cycle) {}
        }
    }

    /// - Input: none; synthetic per-cycle owner, publication and scene lease.
    /// - Output: weak witnesses plus retained scene services.
    /// - What: exercises actual shell bind/rebind/dismantle on detached NSViews;
    ///   no NSWindow, idle-visibility permit, user settings, files or clipboard.
    /// - Dependencies: PassiveOwnedMarkdownTextHost and native render pool.
    private func detachedCycle() throws -> Cycle {
        let pool = RenderedTextViewPool(), lease = pool.createSceneLease()
        let owner = ChatTurnDisplayPolicy.Owner(windowID: lease.ownerID, chatID: "synthetic-r11",
                                               displayGeneration: UUID())
        let scope = PassiveLazyPrependRuntime.Scope(owner: owner, projectRoot: "/synthetic/r11",
                                                    hydrationVisitID: UUID())
        let runtime = PassiveLazyPrependRuntime(), ledger = PassiveChatRemountLedger()
        let revision = UUID()
        let oldID = "old", freshID = "fresh"
        let rawIDs = [oldID, freshID]
        let initial = try #require(runtime.stageBody(scope: scope, sourceRevision: revision,
            rawIDs: rawIDs, displayedIDs: [oldID], ledger: ledger))
        let authority = PassiveLazyOwnedTextPublication()
        authority.record(initial)

        let witness = WeakWitness()
        let host = PassiveOwnedMarkdownTextHost(frame: NSRect(x: 0, y: 0, width: 240, height: 48))
        let menu = FileOpenMenuCoordinator()
        witness.host = host
        witness.menu = menu
        let oldVisit = authority.offer(stamp: initial.stamp, rowID: oldID)
        let oldReceipt = PassiveTextPoolRowReceipt(display: owner, messageID: oldID)
        guard let first = host.bind(visit: oldVisit, receipt: oldReceipt,
            make: { makeLeaf(id: oldID, receipt: oldReceipt, pool: pool, lease: lease, menu: menu) },
            update: { $0.string = "synthetic old row" }) else { throw FixtureError.initialBindFailed }
        witness.first = first
        let initialOwned = host.child === first && first.superview === host
            && host.window == nil && first.window == nil && first.string == "synthetic old row"
        #expect(initialOwned)
        #expect(pool.liveFragments.hasLiveSibling(oldReceipt))
        #expect(pool.occupancy.views == 0)

        let current = try #require(runtime.stageBody(scope: scope, sourceRevision: revision,
            rawIDs: rawIDs, displayedIDs: [freshID], ledger: ledger))
        authority.record(current)
        var staleFactoryRan = false, staleUpdateRan = false
        let staleResult = host.bind(visit: oldVisit, receipt: oldReceipt,
            make: { staleFactoryRan = true; return PathClickTextView() },
            update: { _ in staleUpdateRan = true })
        let deniedStale = staleResult == nil && !staleFactoryRan && !staleUpdateRan
            && host.child === first && first.superview === host && first.string == "synthetic old row"
        #expect(deniedStale)
        #expect(!oldVisit.admitsCurrentRow)

        let freshVisit = authority.offer(stamp: current.stamp, rowID: freshID)
        let freshReceipt = PassiveTextPoolRowReceipt(display: owner, messageID: freshID)
        guard let second = host.bind(visit: freshVisit, receipt: freshReceipt,
            make: { makeLeaf(id: freshID, receipt: freshReceipt, pool: pool, lease: lease, menu: menu) },
            update: { $0.string = "synthetic fresh row" }) else { throw FixtureError.freshBindFailed }
        witness.second = second
        let replaced = second !== first && first.superview == nil && first.window == nil
            && host.child === second && second.superview === host && second.window == nil
            && second.string == "synthetic fresh row"
        #expect(replaced)
        #expect(pool.occupancy(receipt: oldReceipt) == 1)
        #expect(!pool.liveFragments.hasLiveSibling(oldReceipt))
        #expect(pool.liveFragments.hasLiveSibling(freshReceipt))

        host.dismantleOwnedContent()
        host.dismantleOwnedContent() // the delayed/repeated callback cannot return a child twice
        let dismantled = host.child == nil && second.superview == nil && second.window == nil
        #expect(dismantled)
        #expect(pool.occupancy(receipt: oldReceipt) == 1)
        #expect(pool.occupancy(receipt: freshReceipt) == 1)
        #expect(!pool.liveFragments.hasLiveSibling(freshReceipt))
        #expect(pool.occupancy.views == 2)

        // Explicit test teardown of this synthetic owner's detached entries,
        // not an idle/viewport authorization or a derived-cache claim.
        let released = pool.releaseDetached(owner: owner.windowID, returnedAtOrBefore: ContinuousClock.now)
        #expect(released == 2)
        #expect(pool.occupancy.views == 0)
        return Cycle(witness: witness, pool: pool, lease: lease, runtime: runtime,
                     ledger: ledger, authority: authority)
    }

    /// - Input: synthetic row receipt and live scene lease.
    /// - Output: detached native text view with its actual pool-mount registration.
    /// - What: same ownership setup as the renderer, with no OS interaction.
    /// - Dependencies: PathClickTextView and RenderedTextViewPool.
    private func makeLeaf(id: String, receipt: PassiveTextPoolRowReceipt, pool: RenderedTextViewPool,
                          lease: PassiveTextPoolSceneLease, menu: FileOpenMenuCoordinator) -> PathClickTextView {
        let leaf = PathClickTextView()
        leaf.renderPool = pool
        leaf.renderPoolKey = MarkdownAttributedStringBuilder.RenderKey(
            text: id, fontSize: 14, textColorRGBA: 0xFFFFFFFF, isLight: false,
            lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
        leaf.renderPoolOwnerID = receipt.display.windowID
        leaf.renderPoolReturnAuthorization = lease.returnAuthorization
        leaf.renderPoolRowReceipt = receipt
        leaf.menuCoordinator = menu
        leaf.isEditable = false
        leaf.beginPoolMount()
        return leaf
    }
}
