import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистая логика сборки данных рендера строки (`RenderedRowData`): один
/// раз разобранные сегменты, сегменты контента и inline-пути картинок +
/// стабильный хэш для инвалидации.
@Suite("RenderedPairBuilder: сборка данных рендера строки")
struct RenderedPairBuilderTests {

    @Test("build собирает сегменты, сегменты контента и inline-пути")
    func buildCollectsAllData() throws {
        // Реальный PNG-файл, чтобы inlineImagePaths мог его резолвить.
        let imageURL = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rendered-pair-test-\(UUID().uuidString).png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: imageURL)
        defer { try? FileManager.default.removeItem(at: imageURL) }

        let message = Message(
            role: .assistant,
            content: "",
            parts: [
                .text("до ![x](img.png) после"),
                .toolCall(name: "read", args: "{}", result: "ok", callID: "c1"),
                .text("```swift\nlet a = 1\n```"),
                .text("смотри \(imageURL.path)"),
            ],
            reasoning: "думаю",
            isFinished: true
        )
        let row = RenderedPairBuilder.buildRow(message: message, projectRoot: nil)

        // Сегменты markdown ключуются по очищенному тексту.
        let firstText = "до ![x](img.png) после"
        let codeText = "```swift\nlet a = 1\n```"
        #expect(row.segmentsByText[firstText]?.contains(.image(alt: "x", source: "img.png")) == true)
        #expect(row.segmentsByText[firstText]?.contains(.prose("до")) == true)
        #expect(row.segmentsByText[codeText]?.contains { if case .code = $0 { return true }; return false } == true)

        // Сегменты контента: tool-calls + текст.
        let kinds = row.contentSegments.map { segment -> String in
            switch segment {
            case .toolCalls(let calls): return "tools(\(calls.count))"
            case .part(let part):
                if case .text = part { return "text" }
                return "part"
            case .reasoning(_, let blocks): return "reasoning(\(blocks.count))"
            case .approval: return "approval"
            }
        }
        #expect(kinds.contains("tools(1)"))
        #expect(kinds.contains("text"))

        // Inline-пути картинок: только существующие файлы.
        #expect(row.inlineImagePaths.contains(imageURL.path))
        #expect(!row.inlineImagePaths.contains("img.png"))
    }

    @Test("buildRow: displayTexts — очищенные тексты в порядке частей, без повторной чистки (S1d)")
    func buildCarriesDisplayTexts() {
        let message = Message(
            role: .assistant,
            content: "fallback не нужен",
            parts: [
                .text("<think>секрет</think>видимый ответ"),
                .toolCall(name: "read", args: "{}", result: "ok", callID: "c9"),
                .text("второй фрагмент"),
            ],
            isFinished: true
        )
        let row = RenderedPairBuilder.buildRow(message: message, projectRoot: nil)
        let partTexts = ["<think>секрет</think>видимый ответ", "второй фрагмент"]
        #expect(row.displayTexts == MessageContentSanitizerLogic.displayTexts(
            partTexts: partTexts, fallback: message.content))
        // Ключи сегментов — ровно те же очищенные тексты (lookup из строки).
        for text in row.displayTexts {
            #expect(row.segmentsByText[text] != nil)
        }
    }

    @Test("contentHash меняется при изменении текста")
    func hashChangesWithText() {
        let a = Message(role: .assistant, content: "первый вариант", isFinished: true)
        let b = Message(role: .assistant, content: "второй вариант", isFinished: true)
        #expect(RenderedPairBuilder.contentHash(message: a) != RenderedPairBuilder.contentHash(message: b))
    }

    @Test("contentHash меняется при изменении результата тула")
    func hashChangesWithToolResult() {
        let a = Message(
            role: .assistant, content: "",
            parts: [.toolCall(name: "read", args: "{}", result: "ok", callID: "c1")],
            isFinished: true
        )
        let b = Message(
            role: .assistant, content: "",
            parts: [.toolCall(name: "read", args: "{}", result: "изменён", callID: "c1")],
            isFinished: true
        )
        #expect(RenderedPairBuilder.contentHash(message: a) != RenderedPairBuilder.contentHash(message: b))
    }

    @Test("contentHash стабилен для эквивалентных сообщений")
    func hashStableForEqualMessages() {
        let a = Message(
            role: .user, content: "вопрос",
            parts: [.text("вопрос")],
            isFinished: true
        )
        let b = Message(
            role: .user, content: "вопрос",
            parts: [.text("вопрос")],
            isFinished: true
        )
        #expect(RenderedPairBuilder.contentHash(message: a) == RenderedPairBuilder.contentHash(message: b))
    }

    @Test("root проекта входит в хэш: inline-пути картинок зависят от него")
    func projectRootChangesContentHash() throws {
        let message = Message(role: .assistant, content: "смотри images/a.png", isStreaming: false)
        let fileManager = FileManager.default
        let a = fileManager.temporaryDirectory
            .appendingPathComponent("mimo-render-root-a-\(UUID().uuidString)", isDirectory: true).path
        let b = fileManager.temporaryDirectory
            .appendingPathComponent("mimo-render-root-b-\(UUID().uuidString)", isDirectory: true).path
        defer {
            try? fileManager.removeItem(atPath: a)
            try? fileManager.removeItem(atPath: b)
        }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        for root in [a, b] {
            let dir = URL(fileURLWithPath: root).appendingPathComponent("images", isDirectory: true)
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            try png.write(to: dir.appendingPathComponent("a.png"))
        }
        #expect(RenderedPairBuilder.contentHash(message: message, projectRoot: a)
            != RenderedPairBuilder.contentHash(message: message, projectRoot: b))
        #expect(RenderedPairBuilder.contentHash(message: message, projectRoot: a)
            == RenderedPairBuilder.contentHash(message: message, projectRoot: a))
        let rowA = RenderedPairBuilder.buildRow(message: message, projectRoot: a)
        let rowB = RenderedPairBuilder.buildRow(message: message, projectRoot: b)
        #expect(rowA.contentHash != rowB.contentHash)
        #expect(rowA.inlineImagePaths != rowB.inlineImagePaths)
    }

    @Test("compiledContext id: размер + голова/хвост, без полного хэша тела")
    func compiledContextIDIsCheap() {
        let a = MessagePartContent.compiledContext(String(repeating: "a", count: 1_000_000))
        let headDiffers = MessagePartContent.compiledContext(String(repeating: "b", count: 1_000_000))
        // Тело контекста не влияет на раскладку строки (только кнопка
        // «Контекст» и её лист), поэтому id не перечитывает мегабайты —
        // но замена тела той же длины обязана замечаться (голова/хвост).
        #expect(a.id != headDiffers.id)
        let middleDiffers = MessagePartContent.compiledContext(
            String(repeating: "a", count: 500_000) + "b" + String(repeating: "a", count: 499_999)
        )
        #expect(a.id == middleDiffers.id, "середина за пределами головы/хвоста — принятый компромисс цены")
        let c = MessagePartContent.compiledContext(String(repeating: "a", count: 1_000_001))
        #expect(a.id != c.id)
    }

    @Test("contentHash пропускает мегабайтное тело compiledContext, но видит размер")
    func contentHashSkipsHugeCompiledContextPayload() {
        let base = String(repeating: "a", count: 1_000_000)
        let sameLengthOtherBody = String(repeating: "b", count: 1_000_000)
        let a = Message(
            role: .assistant, content: "ответ",
            parts: [.compiledContext(base)],
            isFinished: true
        )
        let b = Message(
            role: .assistant, content: "ответ",
            parts: [.compiledContext(sameLengthOtherBody)],
            isFinished: true
        )
        let c = Message(
            role: .assistant, content: "ответ",
            parts: [.compiledContext(base + "!")],
            isFinished: true
        )
        #expect(RenderedPairBuilder.contentHash(message: a) != RenderedPairBuilder.contentHash(message: b),
                "та же длина, другое тело (голова) — хэш обязан различаться")
        #expect(RenderedPairBuilder.contentHash(message: a) != RenderedPairBuilder.contentHash(message: c))

        let empty = Message(role: .assistant, content: "ответ", isFinished: true)
        let withContext = Message(
            role: .assistant, content: "ответ",
            parts: [.compiledContext(base)],
            isFinished: true
        )
        #expect(RenderedPairBuilder.contentHash(message: empty) != RenderedPairBuilder.contentHash(message: withContext))
    }

    @Test("Хэш учитывает вызвания approvals (карточки одобрения)")
    func hashAccountsForApprovals() {
        let approval = PendingToolApproval(
            id: "ap1", callID: "c1", tool: "write",
            message: "allow?", createdAt: Date()
        )
        let a = Message(
            role: .assistant, content: "",
            parts: [.toolCall(name: "write", args: "{}", result: nil, callID: "c1")],
            isFinished: true
        )
        let b = Message(
            role: .assistant, content: "",
            parts: [.toolCall(name: "write", args: "{}", result: nil, callID: "c1")],
            isFinished: true,
            pendingApprovals: [approval]
        )
        #expect(RenderedPairBuilder.contentHash(message: a) != RenderedPairBuilder.contentHash(message: b))
    }
}
