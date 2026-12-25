import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// RAM-кэш отрендеренных пар сообщений (вопрос + ответ). Хранит только
/// в памяти программы, чистится при выходе. Жизненный цикл записей
/// управляется `RenderedMessageCacheLogic`: 100 пар/чат, 500 глобально,
/// LRU-вытеснение.
@MainActor
@Suite("RenderedMessageStore: RAM-кэш отрендеренных пар", .serialized)
struct RenderedMessageStoreTests {

    /// Свой кэш у каждого теста (книга, п. 3.4: общего синглтона больше нет).
    private let store: RenderedMessageStore

    init() {
        store = RenderedMessageStore()
    }

    /// Стаб данных строки с осмысленным contentHash.
    private func stubRow(contentHash: Int) -> RenderedRowData {
        RenderedRowData(
            contentHash: contentHash,
            displayTexts: [],
            segmentsByText: [:],
            contentSegments: [],
            inlineImagePaths: []
        )
    }

    private func row(
        _ sessionID: String,
        _ pairIndex: Int,
        _ messageID: String,
        _ hash: Int
    ) -> RenderedRowData {
        store.row(
            sessionID: sessionID,
            pairIndex: pairIndex,
            messageID: messageID,
            contentHash: hash
        ) { stubRow(contentHash: hash) }
    }

    @Test("Строка чата использует прогретый рендер с тем же корнем")
    func visibleRowUsesPrewarmedRendering() {
        let key = RenderedMessageKey(sessionID: "chat", pairIndex: 3)
        let message = Message(id: "answer", role: .assistant, content: "**готово**")
        let root = "/fixture/project"
        let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        let prewarmed = RenderedPairBuilder.buildRow(message: message, projectRoot: root)
        _ = store.row(sessionID: key.sessionID, pairIndex: key.pairIndex, messageID: message.id,
                      contentHash: prewarmed.contentHash) { prewarmed }

        let visible = store.row(for: message, at: key, projectRoot: root, imagePaths: imagePaths)

        #expect(visible.displayTexts == ["**готово**"])
        #expect(visible.segmentsByText["**готово**"] == [.prose("**готово**")])
        #expect(store.stats.hits == 1)
        #expect(store.stats.misses == 1, "Рендер был собран только при прогреве")
        #expect(imagePaths.stats.resolves == 0, "Способ отрисовки не пересобрал строку")
    }

    @Test("Single-fragment rows retain a compact segment index and remain exact on cache reread")
    func compactSingleSegmentIndex() throws {
        let key = RenderedMessageKey(sessionID: "compact", pairIndex: 1)
        let text = "Cafe\u{0301}\n![x](img.png)\n```txt\nlet a = 1\n```"
        let message = Message(id: "single", role: .assistant, content: text)
        let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        let first = store.row(for: message, at: key, projectRoot: "/fixture", imagePaths: imagePaths)
        let visible = try #require(first.displayTexts.first)
        #expect(first.displayTexts == [visible])
        let expected = MarkdownMediaSegmentLogic.segments(from: visible)
        #expect(expected.contains(.image(alt: "x", source: "img.png")))
        #expect(expected.contains(.code(language: "txt", code: "let a = 1")))
        guard case .single(let retainedText, let retainedSegments) = first.segmentsByText else {
            Issue.record("One text fragment retained a dictionary instead of compact storage")
            return
        }
        #expect(Array(retainedText.utf8) == Array(visible.utf8))
        #expect(retainedSegments == expected)
        #expect(first.segmentsByText[visible.precomposedStringWithCanonicalMapping] == expected)
        #expect(first.segmentsByText["absent"] == nil)

        let reread = store.row(for: message, at: key, projectRoot: "/fixture", imagePaths: imagePaths)
        guard case .single = reread.segmentsByText else {
            Issue.record("Cache reread lost compact storage")
            return
        }
        #expect(reread.segmentsByText[visible] == expected)
        #expect(store.stats.hits == 1 && store.stats.misses == 1)
        #expect(store.totalPairs == 1)
    }

    @Test("Multi-fragment and empty rows keep equivalent dictionary lookup, including duplicate keys")
    func mappedSegmentIndexKeepsOldLookup() throws {
        let key = RenderedMessageKey(sessionID: "mapped", pairIndex: 1)
        let message = Message(id: "multi", role: .assistant, content: "",
                              parts: [.text("Cafe\u{0301}"), .text("Café"), .text("other")])
        let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })
        let row = store.row(for: message, at: key, projectRoot: "/fixture", imagePaths: imagePaths)
        #expect(row.displayTexts.count == 3)
        var reference: [String: [MarkdownMediaSegment]] = [:]
        for text in row.displayTexts {
            reference[text] = MarkdownMediaSegmentLogic.segments(from: text)
        }
        guard case .mapped(let indexed) = row.segmentsByText else {
            Issue.record("Multi-fragment row lost dictionary storage")
            return
        }
        #expect(indexed == reference)
        #expect(indexed.count == 2)
        for text in row.displayTexts {
            #expect(row.segmentsByText[text] == reference[text])
        }
        guard case .prose(let actual)? = row.segmentsByText["Café"]?.first,
              case .prose(let expected)? = reference["Café"]?.first else {
            Issue.record("Expected duplicate-key prose segments")
            return
        }
        #expect(Array(actual.utf8) == Array(expected.utf8))
        #expect(row.segmentsByText["absent"] == nil)

        let empty = Message(id: "empty", role: .assistant, content: "")
        let emptyRow = store.row(for: empty, at: key, projectRoot: "/fixture", imagePaths: imagePaths)
        #expect(emptyRow.displayTexts.isEmpty)
        guard case .mapped(let emptyIndex) = emptyRow.segmentsByText else {
            Issue.record("Empty row did not preserve empty map semantics")
            return
        }
        #expect(emptyIndex.isEmpty && emptyRow.segmentsByText["absent"] == nil)
    }

    @Test("Горячая строка не перечитывает уже прогретый кэш путей")
    func visibleWarmRowDoesNotTouchWarmImageCache() {
        let key = RenderedMessageKey(sessionID: "chat", pairIndex: 4)
        let message = Message(id: "answer", role: .assistant, content: "./chart.png")
        let root = "/fixture/project"
        let imagePath = root + "/chart.png"
        let imagePaths = ChatImagePathExtractionCache(
            now: { Date(timeIntervalSince1970: 0) },
            resolve: { token, _ in token == "./chart.png" ? imagePath : nil }
        )
        let prewarmed = RenderedPairBuilder.buildRow(message: message, projectRoot: root, imagePaths: imagePaths)
        _ = store.row(sessionID: key.sessionID, pairIndex: key.pairIndex, messageID: message.id,
                      contentHash: prewarmed.contentHash) { prewarmed }
        let pathStats = imagePaths.stats
        #expect(pathStats.misses == 1, "Сначала прогреты кэш путей и строка")

        let visible = store.row(for: message, at: key, projectRoot: root, imagePaths: imagePaths)
        #expect(visible.inlineImagePaths == [imagePath])
        #expect(store.stats.hits == 1)
        #expect(imagePaths.stats.resolves == pathStats.resolves)
        #expect(imagePaths.stats.hits == pathStats.hits && imagePaths.stats.misses == pathStats.misses,
                "Повторный разбор не должен даже обращаться к уже прогретому кэшу путей")
    }

    @Test("Строка перестраивается при смене корня или редактировании сообщения")
    func visibleRowRebuildsWhenRootOrTextChanges() {
        let key = RenderedMessageKey(sessionID: "chat", pairIndex: 3)
        let message = Message(id: "answer", role: .assistant, content: "./chart.png")
        let imagePaths = ChatImagePathExtractionCache(resolve: { token, root in
            guard let root, token.hasPrefix("./") else { return nil }
            return root + "/" + token.dropFirst(2)
        })

        let first = store.row(for: message, at: key, projectRoot: "/fixture/a", imagePaths: imagePaths)
        let moved = store.row(for: message, at: key, projectRoot: "/fixture/b", imagePaths: imagePaths)
        var edited = message
        edited.content = "./diagram.png"
        let changed = store.row(for: edited, at: key, projectRoot: "/fixture/b", imagePaths: imagePaths)
        let reread = store.row(for: edited, at: key, projectRoot: "/fixture/b", imagePaths: imagePaths)

        #expect(first.contentHash == RenderedPairBuilder.contentHash(message: message, projectRoot: "/fixture/a"))
        #expect(moved.contentHash == RenderedPairBuilder.contentHash(message: message, projectRoot: "/fixture/b"))
        #expect(changed.contentHash == RenderedPairBuilder.contentHash(message: edited, projectRoot: "/fixture/b"))
        #expect(reread.contentHash == changed.contentHash)
        #expect(first.inlineImagePaths == ["/fixture/a/chart.png"])
        #expect(moved.inlineImagePaths == ["/fixture/b/chart.png"])
        #expect(changed.inlineImagePaths == ["/fixture/b/diagram.png"])
        #expect(reread.displayTexts == ["./diagram.png"])
        #expect(store.stats.misses == 3)
        #expect(store.stats.hits == 1)
        #expect(store.totalPairs == 1)
        #expect(imagePaths.stats.resolves == 3, "Окно разрешает путь один раз для каждого промаха")
    }

    @Test("Одинаковые сообщения кэшируются отдельно по чату, паре и ID строки")
    func visibleRowRetainsChatPairAndMessageIdentity() {
        let first = RenderedMessageKey(sessionID: "chat-a", pairIndex: 3)
        let second = RenderedMessageKey(sessionID: "chat-b", pairIndex: 3)
        let anotherPair = RenderedMessageKey(sessionID: "chat-a", pairIndex: 4)
        let message = Message(id: "answer", role: .assistant, content: "готово")
        let sibling = Message(id: "different", role: .assistant, content: "готово")
        let imagePaths = ChatImagePathExtractionCache(resolve: { _, _ in nil })

        for (message, key) in [(message, first), (message, second), (message, anotherPair), (sibling, first)] {
            _ = store.row(for: message, at: key, projectRoot: "/fixture", imagePaths: imagePaths)
        }

        #expect(store.stats.hits == 0)
        #expect(store.stats.misses == 4)
        #expect(store.totalPairs == 3)
    }

    @Test("row возвращает данные; повторный запрос с тем же хэшем не строит заново")
    func rowIsIdempotentPerHash() {
        // Статистика кэша глобальная: соседние suites тоже рендерят пары,
        // поэтому сверяем ДЕЛЬТУ вокруг наших двух вызовов, не абсолют.
        let before = store.stats
        var buildCount = 0
        // Уникальный ключ: фиксированный "s1" уже занят другими тестами
        // suite — вставка тогда не происходит и inserts не растёт.
        let session = "idem-\(UUID().uuidString.prefix(6))"
        let first = store.row(
            sessionID: session, pairIndex: 0,
            messageID: "m1", contentHash: 7
        ) {
            buildCount += 1
            return stubRow(contentHash: 7)
        }
        let second = store.row(
            sessionID: session, pairIndex: 0,
            messageID: "m1", contentHash: 7
        ) {
            buildCount += 1
            return stubRow(contentHash: 7)
        }
        let after = store.stats
        #expect(first.contentHash == 7)
        #expect(second.contentHash == 7)
        #expect(buildCount == 1)
        #expect(after.hits - before.hits == 1)
        #expect(after.inserts - before.inserts == 1)
    }

    @Test("Новый хэш по тому же ключу перезаписывает строку")
    func changedHashOverwritesRow() {
        let first = store.row(
            sessionID: "s1", pairIndex: 0,
            messageID: "m1", contentHash: 1
        ) { stubRow(contentHash: 1) }
        let updated = store.row(
            sessionID: "s1", pairIndex: 0,
            messageID: "m1", contentHash: 2
        ) { stubRow(contentHash: 2) }
        #expect(first.contentHash == 1)
        #expect(updated.contentHash == 2)
        #expect(store.totalPairs == 1)
    }

    @Test("Строки одной пары разделяют одну запись, но хранят свои данные")
    func rowsOfSamePairShareRecord() {
        let user = row("s1", 0, "u1", 11)
        let assistant = row("s1", 0, "a1", 22)
        #expect(user.contentHash == 11)
        #expect(assistant.contentHash == 22)
        #expect(store.totalPairs == 1)
        #expect(store.stats.inserts == 1)
    }

    @Test("Свыше 100 пар чата старейшие пары выгружаются из памяти")
    func perChatEvictionRemovesOldestRecords() {
        for i in 0..<105 {
            _ = row("c", i, "u\(i)", i)
        }
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "c", pairIndex: 0)
        ) == nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "c", pairIndex: 4)
        ) == nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "c", pairIndex: 5)
        ) != nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "c", pairIndex: 104)
        ) != nil)
        #expect(store.stats.evictions == 5)
        #expect(store.totalPairs == 100)
    }

    @Test("Свыше 500 пар глобально выгружается самый старый чат")
    func globalEvictionRemovesOldestChatFirst() {
        // Шесть чатов по 90 = 540: чат A теряет 40 старейших пар.
        for chat in ["A", "B", "C", "D", "E", "F"] {
            for i in 0..<90 {
                _ = row(chat, i, "m\(i)", i)
            }
        }
        #expect(store.totalPairs == 500)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "A", pairIndex: 0)
        ) == nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "A", pairIndex: 39)
        ) == nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "A", pairIndex: 40)
        ) != nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "F", pairIndex: 89)
        ) != nil)
        #expect(store.stats.evictions == 40)
    }

    @Test("removeChat чистит все записи чата")
    func removeChatClearsRecords() {
        for i in 0..<10 {
            _ = row("gone", i, "m\(i)", i)
        }
        store.removeChat(sessionID: "gone")
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "gone", pairIndex: 3)
        ) == nil)
        #expect(store.totalPairs == 0)
    }

    @Test("record считает попадания и промахи")
    func recordCountsHitsAndMisses() {
        _ = row("s1", 0, "m1", 1)
        // Первый build — промах, попадание по существующей паре,
        // второй промах — по отсутствующей паре.
        _ = store.record(
            for: RenderedMessageKey(sessionID: "s1", pairIndex: 0)
        )
        _ = store.record(
            for: RenderedMessageKey(sessionID: "s1", pairIndex: 99)
        )
        #expect(store.stats.hits == 1)
        #expect(store.stats.misses == 2)
    }

    @Test("Обращение через row делает чат свежим (LRU)")
    func rowAccessMakesChatFresh() {
        // Пять чатов по 90 пар = 450, затем 60 пар шестого чата.
        for chat in ["A", "B", "C", "D", "E"] {
            for i in 0..<90 {
                _ = row(chat, i, "m\(i)", i)
            }
        }
        // Обращаемся к A через row — A становится свежим.
        _ = row("A", 0, "m0", 0)
        for i in 0..<60 {
            _ = row("F", i, "m\(i)", i)
        }
        // 450 + 60 = 510 > 500: вытесняется самый старый чат B, а не A.
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "A", pairIndex: 0)
        ) != nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "B", pairIndex: 0)
        ) == nil)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "B", pairIndex: 40)
        ) != nil)
        #expect(store.totalPairs == 500)
    }

    @Test("reset полностью очищает кэш и счётчики")
    func resetClearsEverything() {
        _ = row("s1", 0, "m1", 1)
        store.reset()
        #expect(store.totalPairs == 0)
        #expect(store.record(
            for: RenderedMessageKey(sessionID: "s1", pairIndex: 0)
        ) == nil)
        #expect(store.stats.inserts == 0)
        #expect(store.stats.evictions == 0)
    }
}
