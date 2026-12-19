import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("ACP message builder — multimodal fix (plan Раздел 9 Блок 2)")
struct ACPMessageBuilderTests {

    @Test func textOnlyMessageHasStringContent() {
        let msg = ACPMessageBuilder.buildUserMessage(text: "hello", fileNames: [], images: [])
        let dict = msg.json
        #expect(dict["role"]?.stringValue == "user")
        // No images → content is a plain string, not an array
        #expect(dict["content"]?.stringValue != nil)
        #expect((dict["content"]?.stringValue)?.contains("hello") == true)
    }

    @Test func imagesProduceImageURLPartsNotPlaceholder() {
        let msg = ACPMessageBuilder.buildUserMessage(
            text: "describe this",
            fileNames: [],
            images: [(mimeType: "image/png", base64: "iVBORw0KG==")]
        )
        let dict = msg.json
        // With images, content must be an array of parts
        let content = dict["content"]?.arrayValue
        #expect(content != nil)
        // Must contain an image_url part with a data URL
        let imageParts = content?.filter { $0["type"]?.stringValue == "image_url" }
        #expect(imageParts?.count == 1)
        let imageURL = (imageParts?.first?["image_url"]?.objectValue)?["url"]?.stringValue
        #expect(imageURL?.hasPrefix("data:image/png;base64,") == true)
        #expect(imageURL?.contains("iVBORw0KG") == true)
    }

    @Test func noPlaceholderTextForImages() {
        let msg = ACPMessageBuilder.buildUserMessage(
            text: "hi", fileNames: [], images: [(mimeType: "image/jpeg", base64: "/9j/4A==")]
        )
        let dict = msg.json
        let content = dict["content"]?.arrayValue
        // The old bug inserted "[1 image(s) attached]" as text — ensure that's gone
        for part in content ?? [] {
            if let text = part["text"]?.stringValue {
                #expect(!text.contains("image(s) attached"))
            }
        }
    }

    @Test func filesAreListedAsTextPart() {
        let msg = ACPMessageBuilder.buildUserMessage(
            text: "review these", fileNames: ["foo.swift", "bar.swift"], images: []
        )
        // Files-only (no images) → content stays a plain string for compat
        let content = msg.json["content"]?.stringValue
        #expect(content?.contains("foo.swift") == true)
        #expect(content?.contains("bar.swift") == true)
        #expect(content?.contains("Attached files") == true)
    }

    @Test func multipleImagesEachGetOwnPart() {
        let msg = ACPMessageBuilder.buildUserMessage(
            text: "", fileNames: [],
            images: [("image/png", "aaa"), ("image/png", "bbb")]
        )
        let content = msg.json["content"]?.arrayValue
        let imageParts = content?.filter { $0["type"]?.stringValue == "image_url" }
        #expect(imageParts?.count == 2)
    }

    @Test func textAndFilesAndImagesAllPresent() {
        let msg = ACPMessageBuilder.buildUserMessage(
            text: "explain", fileNames: ["readme.md"],
            images: [("image/png", "xxx")]
        )
        let content = msg.json["content"]?.arrayValue
        let textParts = content?.filter { $0["type"]?.stringValue == "text" }
        let imageParts = content?.filter { $0["type"]?.stringValue == "image_url" }
        #expect(textParts?.count == 1)
        #expect(imageParts?.count == 1)
        #expect((textParts?.first?["text"]?.stringValue)?.contains("readme.md") == true)
    }
}
