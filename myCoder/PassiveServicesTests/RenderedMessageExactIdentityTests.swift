import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("RenderedMessageStore: byte-exact cache ownership", .serialized)
struct RenderedMessageExactIdentityTests {
    private let store = RenderedMessageStore()

    private func stubRow(contentHash: Int) -> RenderedRowData {
        RenderedRowData(contentHash: contentHash, displayTexts: [], segmentsByText: [:],
                        contentSegments: [], inlineImagePaths: [])
    }

    private func row(_ sessionID: String, _ pairIndex: Int, _ messageID: String, _ hash: Int) -> RenderedRowData {
        store.row(sessionID: sessionID, pairIndex: pairIndex, messageID: messageID, contentHash: hash) {
            stubRow(contentHash: hash)
        }
    }

    @Test("Byte-distinct canonical chat and message aliases keep independent cached rows")
    func canonicalAliasesDoNotShareRows() throws {
        let firstChat = "chat-\u{00E9}"
        let secondChat = firstChat.decomposedStringWithCanonicalMapping
        let firstRow = "row-\u{00E9}"
        let secondRow = firstRow.decomposedStringWithCanonicalMapping
        try #require(firstChat == secondChat && !firstChat.utf8.elementsEqual(secondChat.utf8))
        try #require(firstRow == secondRow && !firstRow.utf8.elementsEqual(secondRow.utf8))
        let owners = [firstChat, secondChat]
        let messages = [firstRow, secondRow]
        var builds = 0

        // All four equal-looking identities use the SAME contentHash deliberately.
        // A canonical String key cannot hide the bug behind a changed-hash rebuild.
        for (chatIndex, chat) in owners.enumerated() {
            for (rowIndex, messageID) in messages.enumerated() {
                let marker = "\(chatIndex):\(rowIndex)"
                let data = store.row(sessionID: chat, pairIndex: 0, messageID: messageID, contentHash: 7) {
                    builds += 1
                    return RenderedRowData(contentHash: 7, displayTexts: [marker], segmentsByText: [:],
                                           contentSegments: [], inlineImagePaths: [])
                }
                #expect(data.displayTexts == [marker])
            }
        }
        #expect(builds == 4 && store.stats.misses == 4 && store.stats.inserts == 2)
        #expect(store.totalPairs == 2)
        #expect(Set(owners.map { RenderedMessageKey(sessionID: $0, pairIndex: 0) }).count == 2)

        for (chatIndex, chat) in owners.enumerated() {
            let occupancy = store.occupancy(sessionID: chat)
            #expect(occupancy.pairs == 1 && occupancy.rows == 2 && occupancy.displayTextUTF8Bytes == 6)
            for (rowIndex, messageID) in messages.enumerated() {
                let data = store.row(sessionID: chat, pairIndex: 0, messageID: messageID, contentHash: 7) {
                    builds += 1
                    return stubRow(contentHash: 7)
                }
                #expect(data.displayTexts == ["\(chatIndex):\(rowIndex)"])
            }
        }
        #expect(builds == 4 && store.stats.hits == 4)

        let first = try #require(store.record(for: .init(sessionID: firstChat, pairIndex: 0)))
        let second = try #require(store.record(for: .init(sessionID: secondChat, pairIndex: 0)))
        #expect(first.rows.count == 2 && second.rows.count == 2)
        #expect(first.rows[RenderedCacheID(firstRow)]?.displayTexts == ["0:0"])
        #expect(first.rows[RenderedCacheID(secondRow)]?.displayTexts == ["0:1"])
        #expect(second.rows[RenderedCacheID(firstRow)]?.displayTexts == ["1:0"])
        #expect(second.rows[RenderedCacheID(secondRow)]?.displayTexts == ["1:1"])

        let rebuilt = store.row(sessionID: firstChat, pairIndex: 0, messageID: firstRow, contentHash: 8) {
            RenderedRowData(contentHash: 8, displayTexts: ["changed"], segmentsByText: [:],
                            contentSegments: [], inlineImagePaths: [])
        }
        #expect(rebuilt.displayTexts == ["changed"])
        let peer = try #require(store.record(for: .init(sessionID: firstChat, pairIndex: 0)))
        #expect(peer.rows[RenderedCacheID(secondRow)]?.displayTexts == ["0:1"])
    }

    @Test("Per-chat limits, global LRU and removeChat use exact stored chat bytes")
    func aliasChatsHaveIndependentLRU() throws {
        let first = "owner-\u{00E9}"
        let second = first.decomposedStringWithCanonicalMapping
        try #require(first == second && !first.utf8.elementsEqual(second.utf8))
        for owner in [first, second, "B", "C", "D"] {
            for index in 0..<100 {
                _ = row(owner, index, "message", index)
            }
        }
        #expect(store.totalPairs == 500)
        #expect(store.occupancy(sessionID: first).pairs == 100)
        #expect(store.occupancy(sessionID: second).pairs == 100)

        // Only the first owner's per-chat oldest pair is removed; the alias
        // keeps its own 100 pairs and is now the global oldest owner.
        _ = row(first, 100, "message", 100)
        #expect(store.totalPairs == 500 && store.stats.evictions == 1)
        #expect(store.record(for: .init(sessionID: first, pairIndex: 0)) == nil)
        #expect(store.occupancy(sessionID: second).pairs == 100)

        _ = row("E", 0, "message", 0)
        #expect(store.totalPairs == 500 && store.stats.evictions == 2)
        #expect(store.record(for: .init(sessionID: first, pairIndex: 1)) != nil)
        #expect(store.record(for: .init(sessionID: second, pairIndex: 0)) == nil)
        #expect(store.record(for: .init(sessionID: second, pairIndex: 1)) != nil)
        #expect(store.occupancy(sessionID: second).pairs == 99)

        store.removeChat(sessionID: first)
        #expect(store.totalPairs == 400)
        #expect(store.occupancy(sessionID: first).pairs == 0)
        #expect(store.occupancy(sessionID: second).pairs == 99)
        #expect(store.record(for: .init(sessionID: first, pairIndex: 100)) == nil)
        #expect(store.record(for: .init(sessionID: second, pairIndex: 99)) != nil)
        let rebuilt = row(first, 100, "message", 100)
        #expect(rebuilt.contentHash == 100 && store.totalPairs == 401)
        #expect(store.occupancy(sessionID: second).pairs == 99)
    }

}
