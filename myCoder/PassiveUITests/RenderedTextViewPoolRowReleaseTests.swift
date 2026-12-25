import AppKit
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderUI

/// Uses the actual pool and detached TextKit views, without app settings or a chat database.
@MainActor
@Suite("Rendered text view pool row release")
struct RenderedTextViewPoolRowReleaseTests {
    private typealias Owner = ChatTurnDisplayPolicy.Owner
    private typealias Receipt = PassiveTextPoolRowReceipt

    private var profile: MarkdownAttributedStringBuilder.RenderKey {
        .init(text: "same layout across all rows", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
              isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
              codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
    }

    @Test("Same render key cannot release an unrelated row, display, or layout")
    func exactReceiptAndAge() {
        let pool = RenderedTextViewPool()
        let current = Owner(windowID: UUID(), chatID: "a", displayGeneration: UUID())
        let stale = Owner(windowID: current.windowID, chatID: current.chatID, displayGeneration: UUID())
        let otherChat = Owner(windowID: current.windowID, chatID: "b", displayGeneration: current.displayGeneration)
        let otherWindow = Owner(windowID: UUID(), chatID: current.chatID, displayGeneration: current.displayGeneration)
        let target = Receipt(display: current, messageID: "old-row")
        let kept = Receipt(display: current, messageID: "kept-row")
        let oldGeneration = Receipt(display: stale, messageID: target.messageID)
        let otherChatRow = Receipt(display: otherChat, messageID: target.messageID)
        let otherWindowRow = Receipt(display: otherWindow, messageID: target.messageID)
        let now = ContinuousClock.now
        let cutoff = now.advanced(by: .seconds(-300))
        let younger = now.advanced(by: .seconds(-299))
        let renderKey = profile
        for receipt in [target, target, kept, oldGeneration, otherChatRow, otherWindowRow] {
            pool.enqueue(PathClickTextView(), key: renderKey, owner: receipt.display.windowID,
                         returnedAt: cutoff, rowReceipt: receipt)
        }
        // An inconsistent bucket owner strips the provenance on insertion.
        pool.enqueue(PathClickTextView(), key: renderKey, owner: current.windowID,
                     returnedAt: cutoff, rowReceipt: otherWindowRow)
        let recentView = PathClickTextView()
        pool.enqueue(recentView, key: renderKey, owner: current.windowID, returnedAt: younger, rowReceipt: target)
        let attachedView = PathClickTextView()
        pool.enqueue(attachedView, key: renderKey, owner: current.windowID, returnedAt: cutoff, rowReceipt: target)
        let host = NSView(frame: .zero)
        host.addSubview(attachedView)

        #expect(pool.occupancy.views == 9)
        #expect(pool.occupancy(receipt: target) == 4)
        #expect(pool.releaseDetached(display: current, authorizedMessageIDs: [target.messageID],
                                     returnedAtOrBefore: cutoff.advanced(by: .seconds(-1))) == 0)
        #expect(pool.releaseDetached(display: current, authorizedMessageIDs: [target.messageID],
                                     returnedAtOrBefore: cutoff) == 2)
        #expect(pool.releaseDetached(display: current, authorizedMessageIDs: [target.messageID],
                                     returnedAtOrBefore: cutoff) == 0)
        #expect(pool.occupancy.views == 7 && pool.occupancy.profiles == 2 && pool.occupancy.orderedProfiles == 2)
        #expect(pool.occupancy(receipt: target) == 2)
        for receipt in [kept, oldGeneration, otherChatRow, otherWindowRow] {
            #expect(pool.occupancy(receipt: receipt) == 1)
        }
        #expect(attachedView.superview === host)
        #expect(pool.returns == 9 && pool.dequeues == 0 && pool.discards == 0)
    }

    @Test("Last authorized row removes its key and leaves anonymous reuse untouched")
    func removesEmptyBucketOnly() {
        let pool = RenderedTextViewPool()
        let owner = Owner(windowID: UUID(), chatID: "a", displayGeneration: UUID())
        let receipt = Receipt(display: owner, messageID: "old-row")
        let now = ContinuousClock.now
        let anonymous = PathClickTextView()
        let renderKey = profile
        pool.enqueue(anonymous, key: renderKey, returnedAt: now)
        pool.enqueue(PathClickTextView(), key: renderKey, owner: owner.windowID, returnedAt: now, rowReceipt: receipt)
        #expect(pool.releaseDetached(display: owner, authorizedMessageIDs: [], returnedAtOrBefore: now) == 0)
        #expect(pool.releaseDetached(display: owner, authorizedMessageIDs: [receipt.messageID],
                                     returnedAtOrBefore: now) == 1)
        #expect(pool.occupancy(owner: owner.windowID).views == 0)
        #expect(pool.occupancy.profiles == 1 && pool.occupancy.orderedProfiles == 1)
        #expect(pool.dequeue(key: renderKey) === anonymous)
        #expect(pool.occupancy.views == 0 && pool.occupancy.profiles == 0 && pool.occupancy.orderedProfiles == 0)
    }
}
