import Foundation
import Synchronization
import Testing

@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Tool-call role decode failures log metadata only")
struct RoleDecodeLoggingTests {
    enum Stage: CaseIterable {
        case response, arguments

        var label: String {
            switch self {
            case .response: "Parse role response"
            case .arguments: "Parse tool-call arguments"
            }
        }

        func body(_ malformed: String) throws -> Data {
            switch self {
            case .response: return Data(malformed.utf8)
            case .arguments:
                let encoded = try JSONEncoder().encode(malformed)
                return Data(#"{"choices":[{"message":{"tool_calls":[{"function":{"name":"list_dir","arguments":\#(String(decoding: encoded, as: UTF8.self))}}]}}]}"#.utf8)
            }
        }
    }

    enum Shape: CaseIterable {
        case truncated, undecodableNumber

        func makePayload(tag: String, sample: String) -> String {
            switch self {
            case .truncated:
                let opening = "{\"\(tag)\":\""
                let padding = String(repeating: " ", count: 280 - opening.count)
                return opening + padding + sample
            case .undecodableNumber:
                return #"{"\#(tag)":1e400,"note":"\#(sample)"}"#
            }
        }
    }

    @Test("Malformed role envelopes and arguments preserve privacy", arguments: Stage.allCases, Shape.allCases)
    func roleParseFailureDoesNotLogPayload(stage: Stage, shape: Shape) throws {
        let tag = "fixture-field-\(UUID().uuidString)"
        let sample = "fixture-sample-\(UUID().uuidString)"
        SecretRedactor.register(sample)
        let malformed = shape.makePayload(tag: tag, sample: sample)
        let records = Mutex<[String]>([])
        let body = try stage.body(malformed)
        let call = AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            ToolCallRoleClient.parseCall(from: body)
        }
        let lines = records.withLock { $0 }
        let rejected = call == nil
        #expect(rejected)
        #expect(lines.count == 1)
        let line = try #require(lines.first)
        let metadataOnly = line == "⚠️ \(stage.label) (\(malformed.utf8.count) bytes) failed: decode"
        #expect(metadataOnly)
        let redacted = SecretRedactor.redact(line)
        let exposedContent = redacted.contains(sample.prefix(19)) || redacted.contains(tag)
        #expect(!exposedContent)
    }

    @Test("Valid conversions or deliberately ignored shapes do not log parse failures")
    func ordinaryCasesDoNotLog() throws {
        let records = Mutex<[String]>([])
        let valid = try Stage.arguments.body(#"{"path":"fixture-folder","limit":2}"#)
        let noCalls = Data(#"{"choices":[{"message":{"content":"nothing to do"}}]}"#.utf8)
        let nonObjectArguments = try Stage.arguments.body(#"[]"#)
        let deliberateIncomplete = try Stage.arguments.body(#"{"__mycoder_truncated":true}"#)
        let values = AppLog.$failureSink.withValue({ line in records.withLock { $0.append(line) } }) {
            [valid, noCalls, nonObjectArguments, deliberateIncomplete].map(ToolCallRoleClient.parseCall(from:))
        }
        #expect(values.first.flatMap { $0 }?.name == "list_dir")
        #expect(values.first.flatMap { $0 }?.arguments == ["path": "fixture-folder", "limit": "2"])
        #expect(values.dropFirst().allSatisfy { $0 == nil })
        #expect(records.withLock { $0.isEmpty })
    }
}
