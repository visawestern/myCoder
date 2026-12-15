import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Кодек сохранённого черновика: текст+картинки+файлы переживают JSON-цикл,
/// мусор на входе не становится выдуманными вложениями.
@Suite("Chat draft payload — attachments codec")
struct ChatDraftPayloadTests {

    private func image(_ byte: UInt8) -> ClipboardImage {
        ClipboardImage(base64: Data([byte]).base64EncodedString(), mimeType: "image/png")
    }

    @Test("roundtrip: картинки и файлы восстанавливаются как есть")
    func roundTrip() {
        let images = [image(1), image(2)]
        let files = [
            FileInfo(name: "main.swift", type: .swift, path: "/tmp/main.swift"),
            FileInfo(name: "notes.txt", type: .unknown, path: nil)
        ]
        let json = ChatDraftPayload.encode(images: images, files: files)
        let decoded = ChatDraftPayload.decode(json)
        #expect(decoded.images.map(\.base64) == images.map(\.base64))
        #expect(decoded.images.map(\.mimeType) == ["image/png", "image/png"])
        #expect(decoded.files.map(\.name) == ["main.swift", "notes.txt"])
        #expect(decoded.files.map(\.type) == [.swift, .unknown])
        #expect(decoded.files[0].path == "/tmp/main.swift")
        #expect(decoded.files[1].path == nil)
    }

    @Test("пустой набор вложений кодируется в nil")
    func emptyEncodesNil() {
        #expect(ChatDraftPayload.encode(images: [], files: []) == nil)
        #expect(ChatDraftPayload.encode(
            images: [ClipboardImage(base64: "", mimeType: "image/png")], files: []) == nil)
    }

    @Test("мусор и nil декодируются в пустой набор")
    func junkDecodesEmpty() {
        #expect(ChatDraftPayload.decode(nil).images.isEmpty)
        #expect(ChatDraftPayload.decode("not json").files.isEmpty)
        #expect(ChatDraftPayload.decode(#"{"v":99}"#).images.isEmpty)
    }

    @Test("невалидный base64 и неизвестный тип файла не ломают декод")
    func invalidEntriesSkipped() {
        let json = """
        {"v":1,
         "images":[{"base64":"!!!not-base64!!!","mimeType":"image/png"},
                   {"base64":"AQI=","mimeType":"image/jpeg"}],
         "files":[{"name":"a.swift","type":"NOPE","path":"/a"}]}
        """
        let decoded = ChatDraftPayload.decode(json)
        #expect(decoded.images.count == 1)
        #expect(decoded.images.first?.mimeType == "image/jpeg")
        #expect(decoded.files.first?.type == .unknown)
        #expect(decoded.files.first?.name == "a.swift")
    }
}
