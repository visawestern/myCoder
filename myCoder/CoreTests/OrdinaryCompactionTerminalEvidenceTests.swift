import Foundation
import Testing
@testable import MyCoderCore

@MainActor
@Suite("Ordinary durable complete terminal evidence")
struct OrdinaryCompactionTerminalEvidenceTests {
    private typealias V = OrdinaryCompactionTerminalVerifier
    private typealias P = OrdinaryCompactionPhysicalEvidence
    private let validCall = NativeToolCall(id: "call-exact", name: "read_file", arguments: #"{"path":"file.txt"}"#)
    private let toolStart = #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call-exact","type":"function","function":{"name":"read_file","arguments":"{\"path\":"}}]},"finish_reason":null}]}"#
    private let toolEnd = #"{"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"file.txt\"}"}}]},"finish_reason":"tool_calls"}]}"#

    @Test func completeToolOnlySSEWithoutVisibleProseHasVerifiedTerminal() throws {
        let receipt = try #require(V.verifySSE(payloads: [toolStart, toolEnd, #"{"choices":[],"usage":{"prompt_tokens":7}}"#, "[DONE]"],
            status: 200, finishReason: "tool_calls", text: "", nativeCalls: [validCall], nativeProgress: true))
        #expect(receipt.kind == .nativeTools)
        #expect(receipt.framing == .sse)
        #expect(receipt.httpStatus == 200)
        #expect(receipt.finishReason == "tool_calls")
        #expect(receipt.payloadCount == 4)
        #expect(receipt.payloadDigest.count == 32)
    }

    @Test func unknownOrMalformedToolFramesNeverCreateVerifiedReceipt() throws {
        let bad: [[String]] = [
            [toolStart, toolEnd, "not-json", "[DONE]"],
            [toolStart, toolEnd, #"{"error":{"message":"invalid"}}"#, "[DONE]"],
            [toolStart, toolEnd, #"{"choices":[{"delta":{"content":"late"}}]}"#, "[DONE]"],
            [toolStart, "[DONE]"],
            [toolStart, toolEnd, "[DONE]", #"{"choices":[],"usage":{}}"#],
            [toolStart, toolEnd.replacingOccurrences(of: #""index":0"#, with: #""index":1"#), "[DONE]"],
            [toolStart, toolEnd.replacingOccurrences(of: "file.txt", with: "different.txt"), "[DONE]"],
            [#"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-exact","id":"other","function":{"name":"read_file","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#, "[DONE]"]
        ]
        for frames in bad {
            #expect(V.verifySSE(payloads: frames, status: 200, finishReason: "tool_calls",
                text: "", nativeCalls: [validCall], nativeProgress: true) == nil)
        }
        #expect(V.verifySSE(payloads: [toolStart, toolEnd], status: 503, finishReason: "tool_calls",
            text: "", nativeCalls: [validCall], nativeProgress: true) == nil)
    }

    @Test func completeJSONToolOnlyMustHaveActualIDAndValidObjectArguments() throws {
        let valid = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"id":"call-exact","type":"function","function":{"name":"read_file","arguments":"{\"path\":\"file.txt\"}"}}]},"finish_reason":"tool_calls"}]}"#
        #expect(V.verifyCompletion(body: Data(valid.utf8), status: 200, finishReason: "tool_calls",
            text: "", nativeCalls: [validCall], nativeProgress: true)?.kind == .nativeTools)
        let withoutID = valid.replacingOccurrences(of: #""id":"call-exact","#, with: "")
        #expect(V.verifyCompletion(body: Data(withoutID.utf8), status: 200, finishReason: "tool_calls",
            text: "", nativeCalls: [validCall], nativeProgress: true) == nil)
        let duplicate = #"{"choices":[{"message":{"tool_calls":[{"id":"call-exact","function":{"name":"read_file","arguments":"{\"path\":\"a\",\"path\":\"b\"}"}}]},"finish_reason":"tool_calls"}]}"#
        let dupCall = NativeToolCall(id: "call-exact", name: "read_file", arguments: #"{"path":"a","path":"b"}"#)
        #expect(V.verifyCompletion(body: Data(duplicate.utf8), status: 200, finishReason: "tool_calls",
            text: "", nativeCalls: [dupCall], nativeProgress: true) == nil)
    }

    @Test func physicalClaimAloneAndPreclaimResponseCannotMintAcceptance() throws {
        let text = "Exact synthetic summary"
        let raw = try JSONValue.object(["choices":[["message":["content":.string(text)],"finish_reason":"stop"]]]).encoded()
        let terminal = try #require(V.verifyCompletion(body: raw, status: 200,
            finishReason: "stop", text: text, nativeCalls: [], nativeProgress: false))
        let owner = P.Owner(chatID: Data("chat".utf8), turnID: UUID(), requestID: UUID(), attemptID: UUID(),
            routeEpochID: UUID(), providerID: Data("provider".utf8), modelID: Data("model".utf8))
        let claimedBody = Data("source".utf8)
        let preclaim = P.Capture(owner: owner, kind: .summary, commandID: UUID(), expectedBody: claimedBody)
        #expect(preclaim.confirmResponse(terminal) == nil)
        _ = try #require(preclaim.claim(actualBody: claimedBody))
        #expect(preclaim.confirmResponse(terminal) == nil)
        let summary = P.Capture(owner: owner, kind: .summary, commandID: UUID(), expectedBody: claimedBody)
        _ = try #require(summary.claim(actualBody: claimedBody))
        let sr = try #require(summary.confirmResponse(terminal))
        #expect(summary.confirmResponse(terminal) == nil)
        let new = P.Owner(chatID: owner.chatID, turnID: owner.turnID, requestID: UUID(), attemptID: UUID(),
            routeEpochID: owner.routeEpochID, providerID: owner.providerID, modelID: owner.modelID)
        let successor = P.Capture(owner: new, kind: .successor, commandID: new.requestID, expectedBody: claimedBody)
        _ = try #require(successor.claim(actualBody: claimedBody))
        let rr = try #require(successor.confirmResponse(terminal))
        #expect(P.acceptedAfterVerifiedResponses(summary: sr, successor: rr, summaryText: "not the raw summary") == nil)
        #expect(P.acceptedAfterVerifiedResponses(summary: sr, successor: rr, summaryText: text) != nil)
    }
}
