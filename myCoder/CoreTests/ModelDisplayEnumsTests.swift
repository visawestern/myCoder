import Foundation
import Testing
@testable import MyCoderCore

/// Pure display enums in `Models/Message.swift`: icons, labels, file-type
/// detection and the convenience `MessageSendInfo` initializer.
@Suite("Message display enums")
struct ModelDisplayEnumsTests {

    @Test("MessageType id and icons cover every case")
    func messageTypePresentation() {
        #expect(MessageType.allCases.map(\.id) == ["Build", "Plan", "Compose"])
        #expect(MessageType.build.icon == "hammer.fill")
        #expect(MessageType.plan.icon == "text.book.closed")
        #expect(MessageType.compose.icon == "square.and.pencil")
    }

    @Test("Plus menu items expose icons, labels and trigger prefixes")
    func plusMenuPresentation() {
        #expect(PlusMenuItem.allCases.count == 5)
        for item in PlusMenuItem.allCases {
            #expect(item.icon.isEmpty == false)
            #expect(item.label.isEmpty == false)
        }
        #expect(PlusMenuItem.addAttachment.prefix == nil)
        #expect(PlusMenuItem.addPhoto.prefix == nil)
        #expect(PlusMenuItem.insertMention.prefix == "@")
        #expect(PlusMenuItem.insertCommand.prefix == "/")
        #expect(PlusMenuItem.insertSession.prefix == "#")
    }

    @Test("FileType detects every supported extension and assigns colors")
    func fileTypeDetection() {
        let expectations: [(String, FileType)] = [
            ("swift", .swift), ("py", .python), ("python", .python),
            ("js", .javascript), ("javascript", .javascript),
            ("ts", .typescript), ("typescript", .typescript),
            ("css", .css), ("html", .html), ("htm", .html),
            ("dart", .dart), ("json", .json), ("yaml", .yaml),
            ("yml", .yaml), ("md", .markdown), ("markdown", .markdown),
            ("exe", .unknown)
        ]
        for (ext, expected) in expectations {
            #expect(FileType.from(ext: ext) == expected, "extension \(ext)")
        }
        for type in [FileType.html, .css, .javascript, .typescript, .python,
                     .swift, .dart, .json, .yaml, .markdown, .unknown] {
            #expect(type.color.count == 6)
        }
        #expect(FileType.from(ext: "SWIFT") == .swift)
    }

    @Test("MessageSendInfo copies per-model call parameters")
    func sendInfoCopiesParameters() {
        let date = Date(timeIntervalSince1970: 1_000)
        let parameters = ModelCallParameters(
            temperature: 0.3, maxTokens: 2_048, topP: 0.9,
            systemPrompt: "be brief", requestLimitPerMinute: 12,
            tokenQuotaPerMinute: 4_096
        )
        let info = MessageSendInfo(
            parameters: parameters, modelID: "gemma4:31b-cloud",
            providerID: "ollama", variant: "reasoning",
            tools: ["read_file"], sentAt: date
        )
        #expect(info.modelID == "gemma4:31b-cloud")
        #expect(info.providerID == "ollama")
        #expect(info.temperature == 0.3)
        #expect(info.topP == 0.9)
        #expect(info.maxTokens == 2_048)
        #expect(info.systemPrompt == "be brief")
        #expect(info.variant == "reasoning")
        #expect(info.tools == ["read_file"])
        #expect(info.sentAt == date)
    }
}
