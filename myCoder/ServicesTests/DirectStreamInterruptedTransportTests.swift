import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// Actual DirectChatStreamer + URLSession reader, with the existing private fake
/// protocol, no provider catalog/key, no quota/global diagnostics, and no executor.
@MainActor
@Suite("Interrupted tool transport (isolated URLProtocol)")
struct DirectStreamInterruptedTransportTests {
    private typealias ProtocolFixture = DirectChatStreamerSilenceTests.ScriptedSSEProtocol
    private typealias Step = DirectChatStreamerSilenceTests.Step
    private enum UnexpectedRetry: Error { case attempted }
    private let history = [
        DirectChatMessage(role: "system", content: "Synthetic rules"),
        DirectChatMessage(role: "user", content: "Prior request"),
        DirectChatMessage(role: "assistant", content: "Prior reply"),
        DirectChatMessage(role: "user", content: "Synthetic test"),
    ]
    private var wireHistory: [[String: String]] { history.map { ["role": $0.role, "content": $0.content] } }

    @Test("Native or textual tool progress without terminal refuses automatic redispatch")
    func physicalEOFDoesNotRedispatchTool() async throws {
        let rejected = [
            #"data: {"choices":[{"delta":{"content":"partial ","tool_calls":[{"index":0,"id":"fixture","function":{"name":"read_file","arguments":"{"}}]}}]}"#,
            #"data: {"choices":[{"message":{"tool_calls":[{"id":"nameless","function":{"arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"tool_calls":[{"index":-1,"function":{"name":"read_file","arguments":"{}"}}]}}]}"#,
            #"data: {"choices":[{"delta":{"content":"<tool_call>{"}}]}"#,
        ]
        for raw in rejected {
            let receipt = try await run([
                [.send(raw + "\n\n")],
                [.send(#"data: {"choices":[{"delta":{"content":"Unexpected retry"}}]}"# + "\n\ndata: [DONE]\n\n")],
            ], allowsRetry: false)
            #expect(receipt.error is DirectStreamContinuationRefused)
            #expect(receipt.result == nil)
            #expect(receipt.requests == 1)
            #expect(receipt.dispatches == 1)
            #expect(receipt.retryPauses == 0)
            #expect(receipt.wireMessages == [wireHistory])
            #expect(receipt.diagnostics.contains(where: { $0.hasPrefix("[STREAM] ") }))
        }
    }

    @Test("Ordinary partial text or reasoning on EOF is retained without another POST")
    func ordinaryPlainEOFStopsWithPartial() async throws {
        let frames: [(String, String, String)] = [
            (#"data: {"choices":[{"delta":{"content":"First. "}}]}"#, "First. ", ""),
            (#"data: {"choices":[{"delta":{"reasoning_content":"Thinking. "}}]}"#, "", "Thinking. "),
        ]
        for (frame, text, reasoning) in frames {
            let receipt = try await run([
                [.send(frame + "\n\n")],
                [.send(#"data: {"choices":[{"delta":{"content":"Unexpected retry"}}]}"# + "\n\ndata: [DONE]\n\n")],
            ], allowsRetry: false)
            #expect(receipt.error is DirectStreamPartialReplyInterrupted)
            #expect(receipt.result == nil)
            #expect(receipt.requests == 1)
            #expect(receipt.dispatches == 1)
            #expect(receipt.retryPauses == 0)
            #expect(receipt.wireMessages == [wireHistory])
            #expect(receipt.updatedText.last == text)
            #expect(receipt.updatedReasoning.last == reasoning)
            #expect(receipt.diagnostics.contains(where: { $0.hasPrefix("[STREAM] ") }))
        }
    }

    @Test("An empty ordinary EOF reconnects with identical full request and no synthetic message")
    func ordinaryEmptyEOFReconnectsExactWire() async throws {
        let receipt = try await run([
            [.send(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Answer."}}]}"# + "\n\ndata: [DONE]\n\n")],
        ], allowsRetry: true)
        #expect(receipt.error == nil)
        #expect(receipt.result?.content == "Answer.")
        #expect(receipt.result?.continuationsUsed == 0)
        #expect(receipt.requests == 2)
        #expect(receipt.dispatches == 2)
        #expect(receipt.retryPauses > 0)
        #expect(receipt.wireMessages == [wireHistory, wireHistory])
        #expect(receipt.canonicalBodies.first == receipt.canonicalBodies.last)
        #expect(receipt.diagnostics.contains(where: { $0.hasPrefix("[RECONNECT] ") }))
    }

    @Test("Clean output length permits a tail, and an empty EOF of that tail retries the exact body")
    func cleanLengthThenEmptyEOF() async throws {
        let receipt = try await run([
            [.send(#"data: {"choices":[{"delta":{"content":"First. "},"finish_reason":"length"}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"role":"assistant"}}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Second."}}]}"# + "\n\ndata: [DONE]\n\n")],
        ], allowsRetry: true)
        let tail = wireHistory + [
            ["role": "assistant", "content": "First. "],
            ["role": "user", "content": StreamContinuationLogic.continuationPrompt],
        ]
        #expect(receipt.error == nil)
        #expect(receipt.result?.content == "First. Second.")
        #expect(receipt.result?.continuationsUsed == 1)
        #expect(receipt.requests == 3)
        #expect(receipt.dispatches == 3)
        #expect(receipt.retryPauses > 0)
        #expect(receipt.wireMessages == [wireHistory, tail, tail])
        #expect(receipt.canonicalBodies.dropFirst().first == receipt.canonicalBodies.last)
        #expect(receipt.diagnostics.contains(where: { $0.hasPrefix("[CONTINUE] ") }))
    }

    @Test("Partial EOF after confirmed length preserves both visible fragments, never starts a new tail")
    func partialEOFAfterLengthStops() async throws {
        let receipt = try await run([
            [.send(#"data: {"choices":[{"delta":{"content":"First. "},"finish_reason":"length"}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Unconfirmed."}}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Unexpected retry"}}]}"# + "\n\ndata: [DONE]\n\n")],
        ], allowsRetry: false)
        let tail = wireHistory + [
            ["role": "assistant", "content": "First. "],
            ["role": "user", "content": StreamContinuationLogic.continuationPrompt],
        ]
        #expect(receipt.error is DirectStreamPartialReplyInterrupted)
        #expect(receipt.result == nil)
        #expect(receipt.requests == 2)
        #expect(receipt.dispatches == 2)
        #expect(receipt.retryPauses == 0)
        #expect(receipt.wireMessages == [wireHistory, tail])
        #expect(receipt.updatedText.last == "First. Unconfirmed.")
    }

    @Test("Non-agent text stream keeps its existing partial continuation behavior")
    func nonExecutingLegacyPartialEOF() async throws {
        let receipt = try await run([
            [.send(#"data: {"choices":[{"delta":{"content":"First. "}}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Second."}}]}"# + "\n\ndata: [DONE]\n\n")],
        ], allowsRetry: true, requireValidToolStream: false)
        #expect(receipt.error == nil)
        #expect(receipt.result?.content == "First. Second.")
        #expect(receipt.requests == 2)
        #expect(receipt.dispatches == 2)
        #expect(receipt.retryPauses > 0)
        #expect(receipt.wireMessages == [wireHistory, wireHistory + [
            ["role": "assistant", "content": "First. "],
            ["role": "user", "content": StreamContinuationLogic.continuationPrompt],
        ]])
    }

    @Test("Clean length continues, but later interrupted text cannot replay prior native progress")
    func logicalNativeProgressDoesNotRedispatch() async throws {
        let receipt = try await run([
            [.send(#"data: {"choices":[{"delta":{"content":"First fragment. ","tool_calls":[{"index":0,"id":"partial","function":{"arguments":"{"}}]},"finish_reason":"length"}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Second fragment."}}]}"# + "\n\n")],
            [.send(#"data: {"choices":[{"delta":{"content":"Unexpected retry"}}]}"# + "\n\ndata: [DONE]\n\n")],
        ], allowsRetry: false)
        #expect(receipt.error is DirectStreamContinuationRefused)
        #expect(receipt.result == nil)
        #expect(receipt.requests == 2)
        #expect(receipt.dispatches == 2)
        #expect(receipt.retryPauses == 0)
        #expect(receipt.wireMessages == [wireHistory, wireHistory + [
            ["role": "assistant", "content": "First fragment. "],
            ["role": "user", "content": StreamContinuationLogic.continuationPrompt],
        ]])
        #expect(receipt.diagnostics.contains(where: { $0.hasPrefix("[CONTINUE] ") }))
    }

    private struct Receipt {
        let result: DirectChatResult?
        let error: Error?
        let requests: Int
        let dispatches: Int
        let retryPauses: Int
        let diagnostics: [String]
        let wireMessages: [[[String: String]]]
        let canonicalBodies: [Data]
        let updatedText: [String]
        let updatedReasoning: [String]
    }

    /// - Input: the private fake's ordered script and whether the expected plain retry may wait.
    /// - Output: captured real dispatch, pause, diagnostic and terminal receipts.
    /// - What: installs the protocol on a private ephemeral session; uses explicit unbound quota inputs
    ///   and a content-free in-memory diagnostic sink. Any unexpected retry throws before dispatch.
    /// - Dependencies: ScriptedSSEProtocol, TestDefaults, DirectChatStreamer.
    private func run(_ script: [[Step]], allowsRetry: Bool,
                     requireValidToolStream: Bool = true) async throws -> Receipt {
        let host = "\(UUID().uuidString.replacingOccurrences(of: "-", with: "")).silence.mycoder.test"
        let defaults = TestDefaults("oag06-private-stream")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProtocolFixture.self]
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.connectionProxyDictionary = [:]
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 5
        let session = URLSession(configuration: config)
        ProtocolFixture.register(host: host, responses: script)
        defer {
            session.invalidateAndCancel()
            ProtocolFixture.finish(host: host)
            defaults.removeDomain()
        }
        let pauses = SendableBox(0)
        let dispatches = SendableBox(0)
        let diagnosticLines = SendableBox<[String]>([])
        let updatedText = SendableBox<[String]>([])
        let updatedReasoning = SendableBox<[String]>([])
        let allowedDispatches = script.count
        let sink = StreamDiagnostics.Sink(isEnabled: { true }, log: { line in
            diagnosticLines.mutate { $0.append(line) }
        })
        let result: DirectChatResult?
        let failure: Error?
        do {
            result = try await DirectChatStreamer.stream(
                baseURL: "http://\(host)/v1", apiKey: nil, model: "synthetic",
                messages: history,
                timeout: 5, maxContinuations: 2, requireValidToolStream: requireValidToolStream,
                retrySleep: { _ in
                    pauses.mutate { $0 += 1 }
                    // Bounded positive retry path; accidental loops cannot keep the test running.
                    if !allowsRetry || pauses.value > 16 { throw UnexpectedRetry.attempted }
                },
                quotaGate: nil, quotaProviders: [], quotaDefaults: defaults, session: session,
                authorizeDispatch: {
                    guard dispatches.value < allowedDispatches else { throw UnexpectedRetry.attempted }
                },
                onDispatchStarted: { dispatches.mutate { $0 += 1 } },
                diagnostics: sink, onUpdate: { update in
                    updatedText.mutate { $0.append(update.content) }
                    updatedReasoning.mutate { $0.append(update.reasoning) }
                })
            failure = nil
        } catch {
            result = nil
            failure = error
        }
        let requests = ProtocolFixture.requestCount(host: host)
        var wireMessages: [[[String: String]]] = []
        var canonicalBodies: [Data] = []
        for index in 0..<requests {
            let raw = try #require(ProtocolFixture.body(host: host, at: index))
            let object = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
            wireMessages.append(try #require(object["messages"] as? [[String: String]]))
            canonicalBodies.append(try JSONSerialization.data(withJSONObject: object, options: .sortedKeys))
        }
        return Receipt(result: result, error: failure, requests: requests,
                       dispatches: dispatches.value, retryPauses: pauses.value, diagnostics: diagnosticLines.value,
                       wireMessages: wireMessages, canonicalBodies: canonicalBodies,
                       updatedText: updatedText.value, updatedReasoning: updatedReasoning.value)
    }
}
