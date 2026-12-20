import Foundation
import Synchronization
import Testing

@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Direct stream parse failures log metadata only")
struct DirectStreamDecodeLoggingTests {
    enum InvalidFrame: CaseIterable {
        case malformed, truncated, unexpectedNumber

        func payload(tag: String, sample: String) -> String {
            switch self {
            case .malformed:
                return "пример \(sample)"
            case .truncated:
                // The old 300-character preview cuts through this registered value.
                let opening = "{\"\(tag)\":\""
                let padding = String(repeating: " ", count: 280 - opening.count)
                return opening + padding + sample
            case .unexpectedNumber:
                return #"{"\#(tag)":1e400,"note":"\#(sample)"}"#
            }
        }
    }

    @Test("Malformed frames log only byte count and stable category", arguments: InvalidFrame.allCases)
    func invalidFrameDiagnostic(fixture: InvalidFrame) throws {
        let tag = "fixture-field-\(UUID().uuidString)"
        let sample = "fixture-text-\(UUID().uuidString)"
        SecretRedactor.register(sample)
        let payload = fixture.payload(tag: tag, sample: sample)
        let records = Mutex<[String]>([])
        var accumulator = DirectChatStreamAccumulator()
        let update = AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            accumulator.ingest("data: \(payload)")
        }
        let lines = records.withLock { $0 }
        #expect(update == nil)
        #expect(accumulator.content.isEmpty)
        #expect(accumulator.sawDataLine)
        let retainedOriginalFrame = accumulator.rawEvents == [payload]
        #expect(retainedOriginalFrame)
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        let isMetadataOnly = line == "⚠️ Parse stream event (\(payload.utf8.count) bytes) failed: decode"
        #expect(isMetadataOnly)
        // LogFile applies this same redactor before bytes are appended. Assertions
        // use booleans so even RED never puts the record itself in test diagnostics.
        let finalText = SecretRedactor.redact(line)
        let includesFrameContent = finalText.contains(sample.prefix(18)) || finalText.contains(tag)
        #expect(!includesFrameContent)
    }

    @Test("Normal chunks, terminal markers and provider error fields preserve stream semantics")
    func validFramesAndRecoveryAreUnchanged() {
        let records = Mutex<[String]>([])
        var accumulator = DirectChatStreamAccumulator()
        AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            #expect(accumulator.ingest("data: ") == nil)
            #expect(accumulator.ingest(": keep-alive") == nil)
            let first = accumulator.ingest(#"data: {"choices":[{"delta":{"content":"первый"}}]}"#)
            #expect(first?.content == "первый")
            #expect(accumulator.ingest("data: incomplete") == nil)
            #expect(accumulator.ingest(#"data: {"error":{"message":"ordinary provider notice"}}"#) == nil)
            #expect(accumulator.streamError == "ordinary provider notice")
            let second = accumulator.ingest(#"data: {"choices":[{"delta":{"content":" ответ"},"finish_reason":"stop"}]}"#)
            #expect(second?.content == "первый ответ")
            #expect(accumulator.ingest("data: [DONE]")?.content == "первый ответ")
        }
        #expect(accumulator.sawDone)
        #expect(accumulator.finishReason == "stop")
        #expect(accumulator.rawEvents.count == 5)
        #expect(records.withLock { $0.count == 1 })
    }
}
