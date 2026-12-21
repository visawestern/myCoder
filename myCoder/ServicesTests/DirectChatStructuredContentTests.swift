import Foundation
import Testing
@testable import MyCoderServices

@Suite("Direct typed content blocks")
struct DirectChatStructuredContentTests {
    private static let mixed = #"{"model":"fixture","choices":[{"message":{"content":[{"type":"text","text":"Привет, "},{"type":"image_url","image_url":{"url":"about:blank"}},{"type":"text","content":"мир 🌍"}]},"finish_reason":"stop"}],"usage":{"prompt_tokens":12,"completion_tokens":4}}"#

    @Test func fullResponseRendersTheSameTextAsSSE() throws {
        let body = Data(Self.mixed.utf8)
        let direct = try #require(DirectChatClient.parseResponse(body, contextBytes: 64))
        var stream = DirectChatStreamAccumulator()
        _ = stream.ingest("data: " + Self.mixed, contextBytes: 64)

        #expect(direct.content == "Привет, мир 🌍")
        #expect(direct.content == stream.result().content)
        #expect(direct.finishReason == "stop")
        #expect(direct.usage == stream.result().usage)
        #expect(direct.usage?.promptTokens == 12)
        #expect(direct.toolCalls.isEmpty)
        #expect(direct.wireEvidence == .cleanTerminal)
    }

    @Test func plainJSONBodyFromStreamingEndpointRetainsBlocks() throws {
        var stream = DirectChatStreamAccumulator()
        _ = stream.ingest(Self.mixed)
        #expect(!stream.sawDataLine)

        let fallback = try #require(stream.fallbackResult(contextBytes: 41))
        #expect(fallback.content == "Привет, мир 🌍")
        #expect(fallback.usage?.contextBytes == 41)
        #expect(fallback.finishReason == "stop")
    }

    @Test func topLevelMessageUsesTheSameTextDecoder() throws {
        let body = Data(#"{"message":{"content":[{"text":"one"},{"content":" two"}]},"done_reason":"stop"}"#.utf8)
        let direct = try #require(DirectChatClient.parseResponse(body))
        #expect(direct.content == "one two")
        #expect(direct.finishReason == "stop")
    }

    @Test func whitespaceBlocksAndFailureMetadataKeepExistingBoundaries() {
        let whitespace = Data(#"{"choices":[{"message":{"content":[{"type":"text","text":"  "}]}}]}"#.utf8)
        let image = Data(#"{"choices":[{"message":{"content":[{"type":"image_url","image_url":{"url":"about:blank"}}]}}]}"#.utf8)
        let provider = Data(#"{"choices":[{"message":{"content":[{"type":"text","text":"  "}]}}],"error":{"message":"fixture rejected"}}"#.utf8)

        #expect(DirectChatClient.parseResponse(whitespace) == nil)
        #expect(DirectChatClient.failure(forUnparsedBody: whitespace) == .emptyResponse)
        #expect(DirectChatClient.parseResponse(image) == nil)
        #expect(DirectChatClient.failure(forUnparsedBody: image) == .decode)
        #expect(DirectChatClient.failure(forUnparsedBody: provider) == .provider("fixture rejected"))
    }
}
