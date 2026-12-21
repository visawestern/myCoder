import Foundation
import Synchronization
import Testing
import MyCoderCore
import MyCoderServices

@MainActor
@Suite("Server event parse failures only log metadata")
struct SSEEventDecodeLoggingTests {
    @Test("A malformed frame never puts the payload or partial key in the ordinary log",
          arguments: [false, true])
    func invalidFrameDoesNotLeak(truncatedPreview: Bool) throws {
        let sample = "SSE-fixture-\(UUID().uuidString)"
        SecretRedactor.register(sample)
        let tag = "diagnostic-fixture-field"
        let opening = "{\"\(tag)\":\""
        let padding = truncatedPreview ? String(repeating: "🧪", count: 280 - opening.count) : ""
        let badPayload = opening + padding + sample
        let records = Mutex<[String]>([])
        let client = SSEClient()
        var events: [String] = []
        client.onEvent = { type, payload in
            if let label = payload["label"]?.stringValue { events.append("\(type):\(label)") }
        }

        AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            client.processSSEData(": ping\n\ndata: \n\n")
            client.processSSEData("data: \(badPayload)\n\n")
            client.processSSEData("data: {\"payload\":{\"label\":\"no type\"}}\n\n")
            client.processSSEData("data: {\"payload\":{\"type\":\"session.idle\",\"label\":\"готово ✓\"}}\n\n")
        }

        let lines = records.withLock { $0 }
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        let usesOnlyMetadata = line == "⚠️ Parse server event (\(badPayload.utf8.count) bytes) failed: invalidJSON"
        let finalText = SecretRedactor.redact(line)
        let leaksFrameField = finalText.contains(tag)
        let leaksPartialSecret = finalText.contains(sample.prefix(18))
        #expect(usesOnlyMetadata)
        #expect(!leaksFrameField)
        #expect(!leaksPartialSecret)
        #expect(events == ["session.idle:готово ✓"])
    }
}
