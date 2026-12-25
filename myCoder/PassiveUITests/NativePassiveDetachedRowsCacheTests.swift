import AppKit
import Testing
import MyCoderCore
@testable import MyCoderServices
@testable import MyCoderUI

/// Actual native detached pool receipts and the scene-local reconstructible
/// cache consumer. The existing eager panel still supplies idle authority.
@MainActor
@Suite("Passive detached rows release only their scene's derived data")
struct NativePassiveDetachedRowsCacheTests {
    private typealias Owner = ChatTurnDisplayPolicy.Owner

    private var key: MarkdownAttributedStringBuilder.RenderKey {
        .init(text: "fictional detached derived row", fontSize: 14, textColorRGBA: 0xFFFFFFFF,
              isLight: false, lightTheme: "GitHub Light", darkTheme: "GitHub Dark",
              codeFontSize: 13, showLineNumbers: false, wrapLongLines: true, appTheme: .dark)
    }

    @Test("Only actually removed scoped receipt rows evict; sibling, alias, peer, attached, late and legacy rows survive")
    func exactScopedRemovalAndRebuild() throws {
        let pool = RenderedTextViewPool()
        let firstLease = pool.createSceneLease(), secondLease = pool.createSceneLease()
        let firstAuth = firstLease.returnAuthorization, secondAuth = secondLease.returnAuthorization
        let chat = "chat-\u{00E9}", aliasChat = chat.decomposedStringWithCanonicalMapping
        let target = "row-\u{00E9}", aliasID = target.decomposedStringWithCanonicalMapping
        try #require(chat == aliasChat && !chat.utf8.elementsEqual(aliasChat.utf8))
        try #require(target == aliasID && !target.utf8.elementsEqual(aliasID.utf8))
        let first = Owner(windowID: firstLease.ownerID, chatID: chat, displayGeneration: UUID())
        let other = Owner(windowID: secondLease.ownerID, chatID: chat, displayGeneration: UUID())
        let stale = Owner(windowID: firstLease.ownerID, chatID: chat, displayGeneration: UUID())
        let aliasOwner = Owner(windowID: firstLease.ownerID, chatID: aliasChat,
                               displayGeneration: first.displayGeneration)
        let firstScene = WorkspaceRenderedRowsPresentation(ownerID: firstLease.ownerID)
        let secondScene = WorkspaceRenderedRowsPresentation(ownerID: secondLease.ownerID)
        let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        let root = "/synthetic/derived-rows"
        let row = Message(id: target, role: .assistant, content: "**fictional target**")
        let pair = RenderedMessageKey(sessionID: chat, pairIndex: 0)
        let original = firstScene.row(for: row, at: pair, projectRoot: root, imagePaths: imagePaths)
        _ = secondScene.row(for: row, at: pair, projectRoot: root, imagePaths: imagePaths)
        for (id, index) in [(aliasID, 0), ("protected", 0), ("late", 1), ("never", 2),
                            ("legacy", 2), ("attached", 2), ("stale", 2)] {
            _ = firstScene.row(for: Message(id: id, role: .assistant, content: "fictional " + id),
                               at: .init(sessionID: chat, pairIndex: index), projectRoot: root, imagePaths: imagePaths)
        }
        _ = firstScene.row(for: row, at: .init(sessionID: aliasChat, pairIndex: 0),
                           projectRoot: root, imagePaths: imagePaths)
        let counters = firstScene.store.stats
        let firstCount = firstScene.store.occupancy(sessionID: chat)
        #expect(firstCount.rows == 8 && firstCount.pairs == 3)

        let exact = PassiveTextPoolRowReceipt(display: first, messageID: target)
        let sibling = PassiveTextPoolRowReceipt(display: first, messageID: "protected")
        let aliasRow = PassiveTextPoolRowReceipt(display: first, messageID: aliasID)
        let aliasChatRow = PassiveTextPoolRowReceipt(display: aliasOwner, messageID: target)
        let staleRow = PassiveTextPoolRowReceipt(display: stale, messageID: "stale")
        let late = PassiveTextPoolRowReceipt(display: first, messageID: "late")
        let legacy = PassiveTextPoolRowReceipt(display: first, messageID: "legacy")
        let attached = PassiveTextPoolRowReceipt(display: first, messageID: "attached")
        let peer = PassiveTextPoolRowReceipt(display: other, messageID: target)
        let cutoff = ContinuousClock.now
        let later = cutoff.advanced(by: .seconds(1))
        for receipt in [exact, exact, sibling, aliasRow, aliasChatRow, staleRow] {
            pool.enqueue(PathClickTextView(), key: key, authorization: firstAuth,
                         returnedAt: cutoff, rowReceipt: receipt)
        }
        pool.enqueue(PathClickTextView(), key: key, authorization: firstAuth, returnedAt: later, rowReceipt: late)
        pool.enqueue(PathClickTextView(), key: key, owner: firstLease.ownerID, returnedAt: cutoff, rowReceipt: legacy)
        pool.enqueue(PathClickTextView(), key: key, authorization: secondAuth, returnedAt: cutoff, rowReceipt: peer)

        // Simulate a previously detached entry becoming physically attached.
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        let live = PathClickTextView()
        pool.enqueue(live, key: key, authorization: firstAuth, returnedAt: cutoff, rowReceipt: attached)
        host.addSubview(live)
        let authorized: Set<String> = [target, "late", "never", "legacy", "attached", "stale"]
        let denied = pool.releaseDetachedRows(display: first, authorizedMessageIDs: authorized,
                                             returnedAtOrBefore: cutoff, authorization: secondAuth)
        #expect(denied.releasedViewCount == 0 && denied.scopedRows.isEmpty)

        let result = pool.releaseDetachedRows(display: first, authorizedMessageIDs: authorized,
                                             returnedAtOrBefore: cutoff, authorization: firstAuth)
        // Two exact layouts plus one legacy entry were released. Only the two
        // genuine same-lease receipts authorize the single unique derived row.
        #expect(result.releasedViewCount == 3)
        #expect(result.scopedRows == [exact, exact])
        #expect(secondScene.releaseDetachedRows(result, expectedOwner: first, pool: pool, authorization: firstAuth) == 0)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: stale, pool: pool, authorization: firstAuth) == 0)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: aliasOwner, pool: pool, authorization: firstAuth) == 0)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: first, pool: pool, authorization: secondAuth) == 0)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: first, pool: RenderedTextViewPool(),
                                               authorization: firstAuth) == 0)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: first, pool: pool, authorization: firstAuth) == 1)
        #expect(firstScene.store.stats == counters)
        #expect(firstScene.store.occupancy(sessionID: chat).rows == 7)
        #expect(firstScene.store.occupancy(sessionID: chat).pairs == 3)
        #expect(firstScene.store.occupancy(sessionID: aliasChat).rows == 1)
        #expect(secondScene.store.occupancy(sessionID: chat).rows == 1)
        let retainedPair = try #require(firstScene.store.record(for: pair))
        #expect(retainedPair.rows[RenderedCacheID(target)] == nil)
        #expect(retainedPair.rows[RenderedCacheID(aliasID)] != nil && retainedPair.rows["protected"] != nil)
        let lateRecord = try #require(firstScene.store.record(for: .init(sessionID: chat, pairIndex: 1)))
        #expect(lateRecord.rows["late"] != nil)
        let otherRecord = try #require(firstScene.store.record(for: .init(sessionID: chat, pairIndex: 2)))
        for id in ["never", "legacy", "attached", "stale"] {
            #expect(otherRecord.rows[RenderedCacheID(id)] != nil)
        }
        #expect(pool.occupancy(receipt: exact) == 0 && pool.occupancy(receipt: legacy) == 0)
        for receipt in [sibling, aliasRow, aliasChatRow, staleRow, late, attached, peer] {
            #expect(pool.occupancy(receipt: receipt) == 1)
        }
        #expect(live.superview === host)

        let rebuilt = firstScene.row(for: row, at: pair, projectRoot: root, imagePaths: imagePaths)
        #expect(rebuilt.contentHash == original.contentHash && rebuilt.displayTexts == original.displayTexts)
        let originalText = try #require(original.displayTexts.first)
        let originalSegments = try #require(original.segmentsByText[originalText])
        #expect(rebuilt.segmentsByText[originalText] == originalSegments)
        #expect(firstScene.store.stats.misses == counters.misses + 1)
        #expect(firstScene.releaseDetachedRows(result, expectedOwner: first, pool: pool, authorization: firstAuth) == 0)
        #expect(firstScene.store.occupancy(sessionID: chat).rows == 8)

        // A later actual eligible return of the only row in its pair removes
        // that pair; no unrelated live native or derived record is touched.
        let laterResult = pool.releaseDetachedRows(display: first, authorizedMessageIDs: ["late"],
                                                  returnedAtOrBefore: later, authorization: firstAuth)
        #expect(laterResult.releasedViewCount == 1 && laterResult.scopedRows == [late])
        #expect(firstScene.releaseDetachedRows(laterResult, expectedOwner: first, pool: pool, authorization: firstAuth) == 1)
        #expect(firstScene.store.occupancy(sessionID: chat).pairs == 2)
        #expect(firstScene.store.totalPairs == 3)
        let latePair = RenderedMessageKey(sessionID: chat, pairIndex: 1)
        #expect(firstScene.store.record(for: latePair) == nil)
        #expect(firstScene.store.occupancy(sessionID: chat).rows == 7)
        #expect(secondScene.store.occupancy(sessionID: chat).rows == 1)
        withExtendedLifetime((firstLease, secondLease, host, live)) {}
    }

    @Test("A typed removal does not keep the scene lease alive or authorize later release")
    func expiredReceiptCannotEvictDerivedRows() throws {
        let pool = RenderedTextViewPool()
        var lease: PassiveTextPoolSceneLease? = pool.createSceneLease()
        let authorization = try #require(lease?.returnAuthorization)
        let display = Owner(windowID: authorization.ownerID, chatID: "synthetic", displayGeneration: UUID())
        let scene = WorkspaceRenderedRowsPresentation(ownerID: authorization.ownerID)
        let message = Message(id: "old", role: .assistant, content: "fictional expired")
        let pair = RenderedMessageKey(sessionID: display.chatID, pairIndex: 0)
        _ = scene.row(for: message, at: pair, projectRoot: "/synthetic",
                      imagePaths: ChatImagePathExtractionCache(resolve: { _, _ in nil }))
        let receipt = PassiveTextPoolRowReceipt(display: display, messageID: message.id)
        let cutoff = ContinuousClock.now
        pool.enqueue(PathClickTextView(), key: key, authorization: authorization, returnedAt: cutoff, rowReceipt: receipt)
        let result = pool.releaseDetachedRows(display: display, authorizedMessageIDs: [message.id],
                                             returnedAtOrBefore: cutoff, authorization: authorization)
        #expect(result.releasedViewCount == 1 && result.scopedRows == [receipt])
        lease = nil
        #expect(scene.releaseDetachedRows(result, expectedOwner: display, pool: pool, authorization: authorization) == 0)
        #expect(scene.store.occupancy(sessionID: display.chatID).rows == 1)
    }

}
