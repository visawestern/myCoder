import Testing
@testable import MyCoderServices

/// A receipt over the real display-row cache using synthetic content only.
/// No AppEnvironment, renderer, model, chat database, resolver, or timer.
@MainActor
@Suite("Owner-scoped display row cache occupancy")
struct RenderedMessageStoreOccupancyTests {
    private func expectOccupancy(
        _ store: RenderedMessageStore, owner: String, pairs: Int, rows: Int, bytes: Int
    ) {
        let receipt = store.occupancy(sessionID: owner)
        #expect(receipt.pairs == pairs)
        #expect(receipt.rows == rows)
        #expect(receipt.displayTextUTF8Bytes == bytes)
    }

    @Test("Identical displayed text belongs to separate chat records; removing one leaves the other warm")
    func isolatedOwnersAndReplacement() {
        let store = RenderedMessageStore()
        var builds = 0
        func cached(
            owner: String, pair: Int, row: String, hash: Int, texts: [String]
        ) -> RenderedRowData {
            store.row(sessionID: owner, pairIndex: pair, messageID: row, contentHash: hash) {
                builds += 1
                return RenderedRowData(contentHash: hash, displayTexts: texts, segmentsByText: [:],
                                       contentSegments: [], inlineImagePaths: [])
            }
        }

        // Hand-count UTF-8, independent of the implementation's byte counter:
        // shared = 1 + 2 + 4 = 7, combining e + mark + LF = 1 + 2 + 1 = 4,
        // replacement = 3 × 3 + 1 = 10 bytes.
        let shared = "Aé🙂"
        _ = cached(owner: "a", pair: 0, row: "same", hash: 1, texts: [shared, ""])
        _ = cached(owner: "b", pair: 0, row: "same", hash: 1, texts: [shared, ""])
        _ = cached(owner: "a", pair: 0, row: "reply", hash: 2, texts: ["e\u{0301}", "\n"])
        _ = cached(owner: "a", pair: 1, row: "empty", hash: 3, texts: [])
        #expect(builds == 4)

        let before = store.stats
        expectOccupancy(store, owner: "a", pairs: 2, rows: 3, bytes: 11)
        expectOccupancy(store, owner: "b", pairs: 1, rows: 1, bytes: 7)
        expectOccupancy(store, owner: "unknown", pairs: 0, rows: 0, bytes: 0)
        #expect(store.stats == before)
        #expect(store.totalPairs == 3)

        let replacement = cached(owner: "a", pair: 0, row: "same", hash: 4, texts: ["日本語", "!"])
        #expect(replacement.displayTexts == ["日本語", "!"])
        expectOccupancy(store, owner: "a", pairs: 2, rows: 3, bytes: 14)
        expectOccupancy(store, owner: "b", pairs: 1, rows: 1, bytes: 7)

        store.removeChat(sessionID: "a")
        expectOccupancy(store, owner: "a", pairs: 0, rows: 0, bytes: 0)
        expectOccupancy(store, owner: "b", pairs: 1, rows: 1, bytes: 7)
        #expect(store.totalPairs == 1)
        let stillWarm = cached(owner: "b", pair: 0, row: "same", hash: 1, texts: ["unexpected rebuild"])
        #expect(stillWarm.displayTexts == [shared, ""])
        #expect(builds == 5)

        let rebuilt = cached(owner: "a", pair: 0, row: "same", hash: 1, texts: [shared, ""])
        #expect(rebuilt.displayTexts == [shared, ""])
        #expect(builds == 6)
        expectOccupancy(store, owner: "a", pairs: 1, rows: 1, bytes: 7)
        expectOccupancy(store, owner: "b", pairs: 1, rows: 1, bytes: 7)
    }

    @Test("Observing the oldest owner does not promote it in LRU or affect counters")
    func observationDoesNotRefreshAccess() {
        let store = RenderedMessageStore()
        for owner in ["a", "b", "c", "d", "e"] {
            for pair in 0..<RenderedMessageCacheLogic.perChatLimit {
                store.row(sessionID: owner, pairIndex: pair, messageID: "display", contentHash: 1) {
                    RenderedRowData(contentHash: 1, displayTexts: ["x"], segmentsByText: [:],
                                    contentSegments: [], inlineImagePaths: [])
                }
            }
        }
        #expect(store.totalPairs == RenderedMessageCacheLogic.globalLimit)
        let before = store.stats
        // Reading A last must not save it from ordinary capacity eviction.
        expectOccupancy(store, owner: "a", pairs: 100, rows: 100, bytes: 100)
        #expect(store.stats == before)

        store.row(sessionID: "f", pairIndex: 0, messageID: "display", contentHash: 1) {
            RenderedRowData(contentHash: 1, displayTexts: ["x"], segmentsByText: [:],
                            contentSegments: [], inlineImagePaths: [])
        }
        expectOccupancy(store, owner: "a", pairs: 99, rows: 99, bytes: 99)
        expectOccupancy(store, owner: "b", pairs: 100, rows: 100, bytes: 100)
        expectOccupancy(store, owner: "f", pairs: 1, rows: 1, bytes: 1)
        #expect(store.stats.evictions == before.evictions + 1)
        #expect(store.totalPairs == RenderedMessageCacheLogic.globalLimit)
    }
}
