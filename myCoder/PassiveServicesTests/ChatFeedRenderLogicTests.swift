import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Снимок фида для рендера: отображаемые сообщения, номера пар и подписи
/// пауз считаются ОДИН раз на проход `body`, а не заново на каждой строке.
/// Живой фриз 2026-12-07: `displayMessages`/`displayedPairIndices` вызывались
/// внутри `ForEach`, то есть O(строк²) на каждую раскладку.
@Suite("ChatFeedRenderLogic: снимок фида за один проход")
struct ChatFeedRenderLogicTests {

    private func message(_ id: String, role: MessageRole, at date: Date) -> Message {
        Message(id: id, role: role, content: id, timestamp: date)
    }

    @Test("Снимок содержит те же сообщения, что MessageDisplayLogic")
    func snapshotUsesDisplayMessages() {
        let now = Date()
        let messages = [
            message("u1", role: .user, at: now),
            message("a1", role: .assistant, at: now.addingTimeInterval(1)),
        ]
        let snapshot = ChatFeedRenderLogic.snapshot(from: messages)
        #expect(snapshot.messages.map(\.id) == MessageDisplayLogic.messagesForDisplay(messages).map(\.id))
        #expect(snapshot.lastMessageID == "a1")
        #expect(snapshot.count == 2)
    }

    @Test("Номера пар в снимке совпадают с ChatPairIndexLogic")
    func snapshotPairs() {
        let now = Date()
        let messages = [
            message("u1", role: .user, at: now),
            message("a1", role: .assistant, at: now.addingTimeInterval(1)),
            message("u2", role: .user, at: now.addingTimeInterval(2)),
            message("a2", role: .assistant, at: now.addingTimeInterval(3)),
        ]
        let snapshot = ChatFeedRenderLogic.snapshot(from: messages)
        #expect(snapshot.pairIndices == ChatPairIndexLogic.pairIndices(for: snapshot.messages))
        #expect(snapshot.pairIndices["u1"] == 0)
        #expect(snapshot.pairIndices["a1"] == 0)
        #expect(snapshot.pairIndices["u2"] == 1)
        #expect(snapshot.pairIndices["a2"] == 1)
    }

    @Test("Подпись паузы ставится только перед строкой с разрывом >= 5 с")
    func separatorsFollowGapRule() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let messages = [
            message("u1", role: .user, at: start),
            message("a1", role: .assistant, at: start.addingTimeInterval(2)),
            message("a2", role: .assistant, at: start.addingTimeInterval(10)),
            message("u2", role: .user, at: start.addingTimeInterval(11)),
        ]
        let snapshot = ChatFeedRenderLogic.snapshot(from: messages)

        #expect(snapshot.separators.count == snapshot.messages.count)
        #expect(snapshot.separators[0] == nil)
        #expect(snapshot.separators[1] == nil, "разрыв 2 с — не пауза")
        #expect(snapshot.separators[2] == SessionSendLogic.workedDurationLabel(
            since: start.addingTimeInterval(2),
            until: start.addingTimeInterval(10)
        ))
        #expect(snapshot.separators[3] == nil, "разрыв 1 с — не пауза")
    }

    @Test("Снимок пустого фида безопасен")
    func emptyFeed() {
        let snapshot = ChatFeedRenderLogic.snapshot(from: [])
        #expect(snapshot.messages.isEmpty)
        #expect(snapshot.pairIndices.isEmpty)
        #expect(snapshot.lastMessageID == nil)
        #expect(snapshot.separators.isEmpty)
    }

    @Test("Feed rows and stable keys stay identical without the unused sequential dictionary",
          arguments: [11, 4_000])
    func comparePassiveFeedProjectionWork(rowCount: Int) {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let messages = (0..<rowCount).map { index in
            message("fixture-row-\(index)", role: index.isMultiple(of: 2) ? .user : .assistant,
                    at: start.addingTimeInterval(Double(index)))
        }
        let expectedIDs = messages.map(\.id)
        let expectedKeys = ChatPairIndexLogic.pairKeys(for: messages)
        let expectedIndices = ChatPairIndexLogic.pairIndices(for: messages)

        // The old snapshot eagerly built the sequential dictionary as well
        // as the stable keys. The comparison below explicitly restores just
        // that extra work; it is not an AppKit first-pixel measurement.
        func measured(includeSequential: Bool) -> Double {
            let began = DispatchTime.now().uptimeNanoseconds
            let feed = ChatFeedRenderLogic.snapshot(from: messages)
            let sequential = includeSequential ? feed.pairIndices : nil
            let elapsed = DispatchTime.now().uptimeNanoseconds - began

            #expect(feed.messages.map(\.id) == expectedIDs)
            #expect(feed.pairKeys == expectedKeys)
            #expect(feed.lastMessageID == expectedIDs.last)
            #expect(feed.separators.count == rowCount && feed.separators.allSatisfy { $0 == nil })
            if includeSequential { #expect(sequential == expectedIndices) }
            return Double(elapsed) / 1_000_000
        }

        // Warm both paths, then alternate the comparison order. Log actual
        // values; don't make a correctness test depend on wall-clock load.
        _ = measured(includeSequential: true)
        _ = measured(includeSequential: false)
        for sample in 0..<3 {
            let withSequential: Double
            let stableOnly: Double
            if sample.isMultiple(of: 2) {
                withSequential = measured(includeSequential: true)
                stableOnly = measured(includeSequential: false)
            } else {
                stableOnly = measured(includeSequential: false)
                withSequential = measured(includeSequential: true)
            }
            print("P01 passive feed rows=\(rowCount) sample=\(sample) "
                  + "with_sequential_ms=\(withSequential) stable_only_ms=\(stableOnly)")
        }
    }

    @Test("Index view preserves every SwiftUI row ID and offset when a page is prepended",
          arguments: [0, 11, 4_000])
    func indexedMessagesMatchEnumeratedArray(rowCount: Int) {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let messages = (0..<rowCount).map { index in
            message("indexed-row-\(index)", role: index.isMultiple(of: 2) ? .user : .assistant,
                    at: start.addingTimeInterval(Double(index)))
        }
        let feed = ChatFeedRenderLogic.snapshot(from: messages)
        let indexed = feed.indexedMessages
        let reference = Array(feed.messages.enumerated())
        #expect(indexed.count == reference.count)
        #expect(indexed.distance(from: indexed.startIndex, to: indexed.endIndex) == rowCount)
        #expect(indexed.map { $0.offset } == reference.map { $0.offset })
        #expect(indexed.map { $0.element.id } == reference.map { $0.element.id })
        if let last = reference.last {
            let lastIndex = indexed.index(before: indexed.endIndex)
            #expect(indexed[lastIndex].offset == last.offset)
            #expect(indexed[lastIndex].element.id == last.element.id)
        }

        let older = (-3..<0).map { index in
            message("older-\(index)", role: index == -3 ? .user : .assistant,
                    at: start.addingTimeInterval(Double(index)))
        }
        let paged = ChatFeedRenderLogic.snapshot(from: older + messages)
        let retained = paged.indexedMessages.dropFirst(older.count)
        #expect(retained.map { $0.element.id } == indexed.map { $0.element.id })
        #expect(retained.map { $0.offset } == reference.map { $0.offset + older.count })
        #expect(retained.allSatisfy { item in
            paged.pairKeys[item.element.id] == feed.pairKeys[item.element.id]
        })
    }

    @Test("ChatPanelView не пересчитывает фид внутри ForEach")
    func viewBuildsFeedOnceOutsideRows() throws {
        let source = try RepoRoot.chatPanelSourceText
        #expect(source.contains("let feed = ChatFeedRenderLogic.snapshot(from: messageStore.messages)"))
        #expect(source.contains("feed.separators[index]"))
        #expect(source.contains("pairIndex: feed.pairKeys[message.id]"))
        #expect(source.contains("isLatest: message.id == feed.lastMessageID"))
        #expect(!source.contains("workedSeparator(before: index, in: displayMessages)"),
                "вызов displayMessages внутри ForEach снова сделает проход O(строк²)")
        #expect(!source.contains("pairIndex: displayedPairIndices[message.id]"),
                "displayedPairIndices внутри ForEach — второй полный проход на строку")
    }
}
