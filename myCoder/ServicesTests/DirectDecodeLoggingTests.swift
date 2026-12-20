import Foundation
import Synchronization
import Testing

@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct response parsing keeps response contents out of diagnostics")
struct DirectDecodeLoggingTests {
    enum InvalidResponse: CaseIterable {
        case malformed, truncated, unexpectedNumber

        func body(key: String, value: String) -> Data {
            switch self {
            case .malformed:
                return Data("Fixture text: \(value)".utf8)
            case .truncated:
                // A body may end mid-string. Its preview can contain only part of a known value.
                let opening = "{\"\(key)\":\""
                let padding = String(repeating: " ", count: 276 - opening.utf8.count)
                return Data((opening + padding + value).utf8)
            case .unexpectedNumber:
                return Data(#"{"\#(key)":1e400,"note":"\#(value)"}"#.utf8)
            }
        }
    }

    @Test("Failed parsing keeps only byte count and stable decode category", arguments: InvalidResponse.allCases)
    func parseFailureDoesNotLogResponse(fixture: InvalidResponse) throws {
        let key = "fixture-field-\(UUID().uuidString)"
        let value = "fixture-value-\(UUID().uuidString)"
        SecretRedactor.register(value)
        let body = fixture.body(key: key, value: value)
        let records = Mutex<[String]>([])
        let result = AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            DirectChatClient.parseResponse(body)
        }
        #expect(result == nil)
        #expect(DirectChatClient.failure(forUnparsedBody: body) == .decode)
        let lines = records.withLock { $0 }
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        let isMetadataOnly = line == "⚠️ Parse provider response (\(body.count) bytes) failed: decode"
        #expect(isMetadataOnly)
    }

    @Test("Valid provider data still parses and emits no failure")
    func regularSuccessIsUnchanged() {
        let records = Mutex<[String]>([])
        let value = AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            DirectChatClient.parseResponse(Data(#"{"choices":[{"message":{"content":"обычный ответ"}}]}"#.utf8))
        }
        #expect(value?.content == "обычный ответ")
        #expect(records.withLock { $0.isEmpty })
    }

    @Test("Existing error previews still mask decoded nested values", arguments: [false, true])
    func existingStructuredPreviewIsUnchanged(isHTTP: Bool) throws {
        let value = "fixture-value-\(UUID().uuidString)"
        SecretRedactor.register(value)
        let nested = try JSONEncoder().encode(["note": value])
        let data = try JSONEncoder().encode(["error": String(decoding: nested, as: UTF8.self)])
        let body = String(decoding: data, as: UTF8.self)
        let error: DirectChatError = isHTTP ? .http(status: 503, body: body) : .provider(body)
        let detail = error.localizedDescription
        #expect(detail.hasPrefix(isHTTP ? "Provider returned HTTP 503" : "The provider returned an error:"))
        #expect(detail.contains("masked"))
        let exposesValue = detail.contains(value)
        #expect(!exposesValue)
    }
}
