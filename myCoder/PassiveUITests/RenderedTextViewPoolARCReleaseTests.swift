import AppKit
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Verifies real ARC ownership of detached synthetic TextKit views, not process RAM.
@MainActor
@Suite("Rendered text pool detached ownership release")
struct RenderedTextViewPoolARCReleaseTests {
    private final class WeakView {
        weak var reference: PathClickTextView?
        // Swift Testing sees only a Boolean, never a strong snapshot of the
        // native view. The box itself may safely be retained by the test.
        var isAlive: Bool { reference != nil }
    }

    @Test("Exact row release deallocates its detached view and retains another owner's view")
    func releasesOnlyOwnedView() async throws {
        let pool = RenderedTextViewPool()
        let first = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture", displayGeneration: UUID())
        let second = ChatTurnDisplayPolicy.Owner(windowID: UUID(), chatID: "fixture", displayGeneration: UUID())
        let firstRow = PassiveTextPoolRowReceipt(display: first, messageID: "row")
        let secondRow = PassiveTextPoolRowReceipt(display: second, messageID: "row")
        let key = MarkdownAttributedStringBuilder.RenderKey(
            text: "same synthetic render profile", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
            isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
            codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark
        )
        let cutoff = ContinuousClock.now.advanced(by: .seconds(-300))
        let releasedView = WeakView()
        let retainedView = WeakView()
        let unpooledControl = WeakView()

        autoreleasepool {
            let a = PathClickTextView(), b = PathClickTextView(), c = PathClickTextView()
            releasedView.reference = a
            retainedView.reference = b
            unpooledControl.reference = c
            pool.enqueue(a, key: key, owner: first.windowID, returnedAt: cutoff, rowReceipt: firstRow)
            pool.enqueue(b, key: key, owner: second.windowID, returnedAt: cutoff, rowReceipt: secondRow)
        }
        #expect(releasedView.isAlive && retainedView.isAlive)
        #expect(pool.occupancy.views == 2)
        let removed = autoreleasepool {
            pool.releaseDetached(display: first, authorizedMessageIDs: [firstRow.messageID],
                                 returnedAtOrBefore: cutoff)
        }
        #expect(removed == 1)
        // A fresh unpooled NSTextView is the independent native-lifetime
        // control. AppKit may finish deferred native releases on a later
        // main-actor turn. Require genuine destruction within a bounded wait.
        let deadline = ContinuousClock.now + .seconds(4)
        while (releasedView.isAlive || unpooledControl.isAlive), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!unpooledControl.isAlive, "A never-pooled native view must also deallocate")
        #expect(!releasedView.isAlive, "The released native view must actually deallocate")
        #expect(retainedView.isAlive)
        #expect(pool.occupancy(receipt: firstRow) == 0)
        #expect(pool.occupancy(receipt: secondRow) == 1)
        #expect(pool.occupancy.views == 1 && pool.occupancy.profiles == 1 && pool.occupancy.orderedProfiles == 1)
    }
}
