import AppKit
import Combine
import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// The isolated passive render-seed projection and its original-admission oracle.
@MainActor
@Suite("Passive rendered prewarm admission")
struct PassiveRenderedPrewarmAdmissionTests {
    /// - Input: сообщения окна (включая стримящее) и корень проекта.
    /// - Output: строки только нестримящих, по id, с совпадающим хэшем.
    /// - What: параллельная подготовка рендера при открытии чата строит
    ///   данные вне главного потока и сеет кэш (S1f).
    /// - Dependencies: `MessageStore.prepareRenderedSeeds`.
    @Test("Параллельный преварм строит строки нестримящих сообщений (S1f)")
    func prewarmRenderedRowsSkipsStreaming() {
        let done = Message(id: "p1", role: .assistant, content: "**готово**", isFinished: true)
        let streaming = Message(id: "p2", role: .assistant, content: "ещё идёт", isStreaming: true)
        let seeds = MessageStore.prepareRenderedSeeds(messages: [done, streaming], projectRoot: "/p")
        #expect(seeds.map(\.messageID) == ["p1"])
        #expect(seeds.first?.row.contentHash == RenderedPairBuilder.contentHash(message: done, projectRoot: "/p"))
        #expect(seeds.first?.row.displayTexts == ["**готово**"])
    }

    @Test("Passive prewarm preserves the original cache admissions and feed order")
    func prewarmMatchesOriginalAdmission() throws {
        let root = "/p01-synthetic"
        let oldAnchor = Message(id: "earlier-user", role: .user, content: "Older question")
        let longResponse = (0..<248).map {
            Message(id: "part-\($0)", role: .assistant, content: "Part **\($0)**", isFinished: true)
        }
        let tail = [
            Message(id: "new-user", role: .user, content: "New question"),
            Message(id: "thinking", role: .assistant, content: "", reasoning: "Hidden analysis", isFinished: true),
            Message(id: "folded", role: .assistant, content: "Reply after folding", isFinished: true),
            Message(id: "empty", role: .assistant, content: "", isFinished: true),
            Message(id: "stable", role: .assistant, content: "Final reply", isFinished: true),
            Message(id: "active-user", role: .user, content: "Active question"),
            Message(id: "active", role: .assistant, content: "Still typing", isStreaming: true)
        ]
        let messages = [oldAnchor] + longResponse + tail
        let snapshot = ChatFeedRenderLogic.snapshot(from: messages)
        let legacyRows = Dictionary(uniqueKeysWithValues: messages.suffix(120).filter { !$0.isStreaming }.map {
            ($0.id, RenderedPairBuilder.buildRow(message: $0, projectRoot: root))
        })
        let expected = snapshot.messages.compactMap { message -> (String, Int, RenderedRowData)? in
            guard !message.isStreaming, let prior = legacyRows[message.id], let key = snapshot.pairKeys[message.id],
                  prior.contentHash == RenderedPairBuilder.contentHash(message: message, projectRoot: root)
            else { return nil }
            return (message.id, key, prior)
        }
        let seeds = MessageStore.prepareRenderedSeeds(messages: messages, projectRoot: root)

        #expect(seeds.map(\.messageID) == expected.map { $0.0 })
        #expect(seeds.map(\.pairKey) == expected.map { $0.1 })
        #expect(seeds.map { $0.row.contentHash } == expected.map { $0.2.contentHash })
        let first = try #require(seeds.first)
        #expect(first.pairKey == ChatPairIndexLogic.stableKey(oldAnchor.id))
        #expect(seeds.contains { $0.messageID == "stable" })
        #expect(seeds.allSatisfy { !["thinking", "folded", "empty", "active"].contains($0.messageID) })
        #expect(legacyRows.count == seeds.count + 3)
        for (seed, (_, _, prior)) in zip(seeds, expected) {
            #expect(seed.row.displayTexts == prior.displayTexts)
            #expect(seed.row.inlineImagePaths == prior.inlineImagePaths)
            #expect(seed.row.contentSegments.map(\.id) == prior.contentSegments.map(\.id))
            for displayText in prior.displayTexts {
                #expect(seed.row.segmentsByText[displayText] == prior.segmentsByText[displayText])
            }
        }
    }
}
