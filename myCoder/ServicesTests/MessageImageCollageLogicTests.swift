import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// C5 (жалоба владельца 2026-11-09, скриншот): «картинки >1 в сообщении идут
/// в столбик внизу — нужен коллаж: одна большая + остальные сбоку».
///
/// Здесь проверяется чистая раскладка, без SwiftUI:
///   - 1 картинка  → одна обычная;
///   - 2 картинки  → пара;
///   - 3+ картинок → большая + колонка миниатюр;
///   - больше 4    → на последней миниатюре счётчик скрытых (`+N`).
///
/// Отдельно проверяется, что `.image`-части больше не попадают в вертикальный
/// поток текста (их рисует коллаж), а legacy `attachedImages` не дублируются.
@MainActor
@Suite("Коллаж картинок в сообщении (C5)")
struct MessageImageCollageLogicTests {

    // MARK: - Раскладка

    @Test("Нет картинок — нет коллажа")
    func empty() {
        #expect(MessageImageCollageLogic.layout(imageCount: 0) == .empty)
        #expect(MessageImageCollageLogic.layout(imageCount: -1) == .empty)
    }

    @Test("Одна картинка — обычный одиночный рендер")
    func single() {
        #expect(MessageImageCollageLogic.layout(imageCount: 1) == .single)
    }

    @Test("Две картинки — пара одинакового размера")
    func pair() {
        #expect(MessageImageCollageLogic.layout(imageCount: 2) == .pair)
    }

    @Test("Три картинки — большая + две миниатюры")
    func three() {
        #expect(
            MessageImageCollageLogic.layout(imageCount: 3)
                == .featured(sideCount: 2, hiddenCount: 0)
        )
    }

    @Test("Четыре картинки — большая + три миниатюры без счётчика")
    func four() {
        #expect(
            MessageImageCollageLogic.layout(imageCount: 4)
                == .featured(sideCount: 3, hiddenCount: 0)
        )
    }

    @Test("Семь картинок — большая + три миниатюры, на последней +3")
    func seven() {
        #expect(
            MessageImageCollageLogic.layout(imageCount: 7)
                == .featured(sideCount: 3, hiddenCount: 3)
        )
    }

    @Test("Количество миниатюр ограничено и настраиваемо")
    func sideLimitIsConfigurable() {
        #expect(
            MessageImageCollageLogic.layout(imageCount: 10, maxSideImages: 2)
                == .featured(sideCount: 2, hiddenCount: 7)
        )
        #expect(
            MessageImageCollageLogic.layout(imageCount: 5, maxSideImages: 0)
                == .featured(sideCount: 0, hiddenCount: 4)
        )
    }

    // MARK: - Источник картинок

    private func userMessage(
        parts: [MessagePartContent],
        attachedImages: [ClipboardImage]? = nil
    ) -> Message {
        Message(
            role: .user,
            content: "look",
            parts: parts,
            isFinished: true,
            attachedImages: attachedImages
        )
    }

    @Test("Картинки берутся из .image-частей в исходном порядке")
    func imagesFromPartsInOrder() {
        let message = userMessage(parts: [
            .text("look"),
            .image(base64: "AAA", mimeType: "image/png"),
            .image(base64: "BBB", mimeType: "image/jpeg"),
        ])

        let images = MessageDisplayLogic.imagesForDisplay(message)
        #expect(images.count == 2)
        #expect(images.map(\.base64) == ["AAA", "BBB"])
        #expect(images.map(\.mimeType) == ["image/png", "image/jpeg"])
    }

    @Test("Legacy attachedImages не дублируются, когда есть .image-части")
    func legacyImagesNotDuplicated() {
        let message = userMessage(
            parts: [.image(base64: "AAA", mimeType: "image/png")],
            attachedImages: [ClipboardImage(base64: "LEGACY", mimeType: "image/png")]
        )
        let images = MessageDisplayLogic.imagesForDisplay(message)
        #expect(images.map(\.base64) == ["AAA"])
    }

    @Test("Без .image-частей используются legacy attachedImages")
    func legacyImagesFallback() {
        let message = userMessage(
            parts: [.text("look")],
            attachedImages: [
                ClipboardImage(base64: "LEGACY-1", mimeType: "image/png"),
                ClipboardImage(base64: "LEGACY-2", mimeType: "image/jpeg"),
            ]
        )
        let images = MessageDisplayLogic.imagesForDisplay(message)
        #expect(images.map(\.base64) == ["LEGACY-1", "LEGACY-2"])
    }

    @Test("Пустые картинки не попадают в коллаж")
    func emptyImagesSkipped() {
        let message = userMessage(parts: [
            .image(base64: "", mimeType: "image/png"),
            .image(base64: "BBB", mimeType: "image/png"),
        ])
        #expect(MessageDisplayLogic.imagesForDisplay(message).map(\.base64) == ["BBB"])
    }

    @Test(".image-части исключаются из вертикального потока текста")
    func imagePartsRemovedFromContentFlow() {
        let parts: [MessagePartContent] = [
            .text("look"),
            .image(base64: "AAA", mimeType: "image/png"),
            .text("and this"),
        ]
        let filtered = MessageDisplayLogic.withoutImageParts(parts)

        #expect(filtered.count == 2)
        #expect(filtered.contains { if case .text("look") = $0 { return true }; return false })
        #expect(filtered.contains { if case .text("and this") = $0 { return true }; return false })
        #expect(!filtered.contains { if case .image = $0 { return true }; return false })
    }
}

@Suite("Bounded passive image collage projection")
struct MessageImageCollageProjectionTests {
    private func embedded(_ index: Int) -> MessagePartContent {
        // Synthetic bytes only: no file, decode or application state. Repeated
        // payloads remain distinct tiles; MIME, not only bytes, is preserved.
        let payload = Data([UInt8(index % 3), 42]).base64EncodedString()
        return .image(base64: payload, mimeType: index.isMultiple(of: 2) ? "image/png" : "image/jpeg")
    }

    private func message(count: Int) -> Message {
        var parts: [MessagePartContent] = [.text("fixture")]
        for index in 0..<count {
            if index.isMultiple(of: 2) { parts.append(.image(base64: "", mimeType: "image/png")) }
            parts.append(embedded(index))
        }
        return Message(role: .assistant, content: "fixture", parts: parts)
    }

    private func compare(_ projection: MessageImageCollageProjection, to previous: [ClipboardImage]) {
        let layout = MessageImageCollageLogic.layout(imageCount: previous.count)
        let visibleCount: Int
        switch layout {
        case .empty: visibleCount = 0
        case .single: visibleCount = 1
        case .pair: visibleCount = 2
        case .featured(let sideCount, _): visibleCount = 1 + sideCount
        }
        #expect(projection.totalImageCount == previous.count)
        #expect(projection.visibleImages.count == visibleCount)
        #expect(projection.visibleImages.map(\.base64) == Array(previous.prefix(visibleCount)).map(\.base64))
        #expect(projection.visibleImages.map(\.mimeType) == Array(previous.prefix(visibleCount)).map(\.mimeType))
        #expect(MessageImageCollageLogic.layout(imageCount: projection.totalImageCount) == layout)
    }

    @Test("Every layout keeps the previous visible payloads, MIME and complete hidden count",
          arguments: [0, 1, 2, 3, 4, 5, 7, 64])
    func boundsAndOrder(count: Int) {
        let input = message(count: count)
        compare(MessageDisplayLogic.imagesForCollage(input), to: MessageDisplayLogic.imagesForDisplay(input))
    }

    @Test("Legacy fallback keeps original image identities only when no nonempty part exists")
    func legacyPrecedence() {
        let attachments = [
            ClipboardImage(base64: "", mimeType: "image/png"),
            ClipboardImage(base64: "AA==", mimeType: "image/jpeg"),
            ClipboardImage(base64: "AA==", mimeType: "image/png"),
            ClipboardImage(base64: "AB==", mimeType: "image/png"),
            ClipboardImage(base64: "AC==", mimeType: "image/png"),
            ClipboardImage(base64: "AD==", mimeType: "image/png")
        ]
        let fallback = Message(role: .user, content: "fixture",
                               parts: [.image(base64: "", mimeType: "image/png")], attachedImages: attachments)
        let prior = MessageDisplayLogic.imagesForDisplay(fallback)
        let projection = MessageDisplayLogic.imagesForCollage(fallback)
        compare(projection, to: prior)
        #expect(projection.visibleImages.map(\.id) == Array(prior.prefix(4)).map(\.id))
        let preferred = Message(role: .user, content: "fixture", parts: [embedded(1), embedded(1)],
                                attachedImages: attachments)
        let selected = MessageDisplayLogic.imagesForCollage(preferred)
        compare(selected, to: MessageDisplayLogic.imagesForDisplay(preferred))
        #expect(selected.totalImageCount == 2)
    }

    @Test("Browser marker and empty image preserve valid legacy fallback")
    func emptyBrowserPartKeepsLegacyAttachment() {
        let legacy = ClipboardImage(base64: "AQID", mimeType: "image/jpeg")
        let parts: [MessagePartContent] = [
            .toolCall(name: "browser_fetch", args: "{}", result: "ok", callID: "call"),
            .image(base64: "", mimeType: "image/png")
        ]
        let input = Message(role: .assistant, content: "fixture", parts: parts, attachedImages: [legacy])
        #expect(MessageDisplayLogic.browserScreenshotTimeline(input) == nil)
        let projection = MessageDisplayLogic.imagesForCollage(input)
        #expect(projection.totalImageCount == 1)
        #expect(projection.visibleImages.map(\.id) == [legacy.id])
    }

    @Test("Two distinct screenshots render beside their own calls, ignoring empty placeholders")
    func browserScreenshotCallOrder() throws {
        let parts: [MessagePartContent] = [
            .toolCall(name: "browser_fetch", args: "{}", result: "one", callID: "first"),
            .image(base64: "", mimeType: "image/png"),
            .image(base64: "AQ==", mimeType: "image/png"),
            .toolCall(name: "browser_fetch", args: "{}", result: "two", callID: "second"),
            .image(base64: "Ag==", mimeType: "image/png"),
            .text("Final answer")
        ]
        let input = Message(role: .assistant, content: "Final answer", parts: parts)
        let timeline = try #require(MessageDisplayLogic.browserScreenshotTimeline(input))
        let events = timeline.map { segment -> String in
            switch segment {
            case .toolCalls(let calls): return calls.compactMap(\.callID).joined(separator: ",")
            case .part(.image(let base64, let mime)): return "\(mime):\(base64)"
            case .part(.text(let text)): return text
            default: return "unexpected"
            }
        }
        #expect(events == ["first", "image/png:AQ==", "second", "image/png:Ag==", "Final answer"])
        #expect(MessageDisplayLogic.browserScreenshotTimeline(
            Message(role: .user, content: "user", parts: parts)) == nil)
        #expect(MessageDisplayLogic.browserScreenshotTimeline(
            Message(role: .assistant, content: "ordinary", parts: [.image(base64: "AQ==", mimeType: "image/png")])) == nil)
    }

    @Test("Report old twice-built image lists versus the bounded single projection")
    func comparativeProjection() {
        let clock = ContinuousClock()
        for count in [1, 4, 32, 128] {
            let input = message(count: count)
            let expected = MessageDisplayLogic.imagesForDisplay(input)
            for sample in 0..<4 {
                for before in sample.isMultiple(of: 2) ? [true, false] : [false, true] {
                    let start = clock.now
                    if before {
                        // Match the old branch: the first list selected the
                        // image-content path; the second supplied the collage.
                        let nonempty = !MessageDisplayLogic.imagesForDisplay(input).isEmpty
                        let old = nonempty ? MessageDisplayLogic.imagesForDisplay(input) : []
                        let elapsed = start.duration(to: clock.now)
                        // Check the subset the old view indexed; the comparison
                        // itself is outside the timing interval.
                        let visible = old.prefix(1 + MessageImageCollageLogic.maxSideImages)
                        #expect(old.count == expected.count)
                        #expect(visible.map(\.base64) == Array(expected.prefix(visible.count)).map(\.base64))
                        #expect(visible.map(\.mimeType) == Array(expected.prefix(visible.count)).map(\.mimeType))
                        print("P01_IMAGE_PROJECTION count=\(count) sample=\(sample + 1) variant=before "
                              + "duration=\(elapsed) total=\(old.count) visible=\(visible.count)")
                    } else {
                        let actual = MessageDisplayLogic.imagesForCollage(input)
                        let elapsed = start.duration(to: clock.now)
                        compare(actual, to: expected)
                        print("P01_IMAGE_PROJECTION count=\(count) sample=\(sample + 1) variant=after "
                              + "duration=\(elapsed) total=\(actual.totalImageCount) visible=\(actual.visibleImages.count)")
                    }
                }
            }
        }
    }
}
