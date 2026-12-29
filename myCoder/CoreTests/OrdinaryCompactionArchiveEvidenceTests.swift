import Foundation
import Testing
@testable import MyCoderCore

@Suite("Ordinary compaction archive source interval")
struct OrdinaryCompactionArchiveEvidenceTests {
    private typealias E = OrdinaryCompactionArchiveEvidence
    private typealias P = OrdinaryEstimatedCompactionFallback
    private typealias C = OrdinaryContextOverflowClassifier
    private let chat = Data("chat-é".utf8)
    private let endpoint = Data("https://synthetic.invalid/v1".utf8)
    private let turn = UUID()
    private let epoch = UUID()

    private func owner(chat: Data? = nil, routeChanged: Bool = false) -> C.Owner {
        .init(chatID: chat ?? self.chat, turnID: routeChanged ? UUID() : turn,
            requestID: UUID(), attemptID: UUID(), routeEpochID: routeChanged ? UUID() : epoch,
            providerID: Data("provider".utf8), modelID: Data("model".utf8))
    }
    private func msg(_ role: String, _ content: String) -> JSONValue {
        ["role": .string(role), "content": .string(content)]
    }
    private func body(leading: String = "harness", old: String = "é", current: String = "current",
                      add: Bool = false) throws -> (Data, P.Layout) {
        var groups: [P.Group] = [.init(id: Data("1".utf8), messageCount: 2, state: .completed),
            .init(id: Data("2".utf8), messageCount: 2, state: .completed)]
        var messages = [msg("system", leading), msg("user", old), msg("assistant", String(repeating: "old", count: 500)),
                        msg("user", "retained"), msg("assistant", "answer")]
        if add {
            groups.append(.init(id: Data("3".utf8), messageCount: 2, state: .completed))
            messages += [msg("user", "older current"), msg("assistant", "new answer")]
        }
        messages.append(msg("user", current))
        let value: JSONValue = ["model": "model", "messages": .array(messages), "stream": true, "max_tokens": 20,
            "tools": [["type": "function", "function": ["name":"inspect"]]]]
        return (try value.encoded(), .init(leadingMessageCount: 1, priorGroups: groups, trailingMessageCount: 1))
    }
    private enum Failure: Error { case noPlan }
    private func record() throws -> E.Replacement {
        let original = try body()
        let initial = owner()
        let event = C.Observation.httpResponse(.init(owner: initial, api: .openAICompatibleChatCompletions,
            status: 400, body: .complete(Data(#"{"error":{"code":"context_length_exceeded","type":"invalid_request_error"}}"#.utf8)),
            payloadState: .noAcceptedModelPayload))
        let overflow = try #require(C.classify(event, currentOwner: initial))
        let request = P.Request(owner: initial, encodedBody: original.0, layout: original.1,
            limits: .init(maximumSourceBytes: 10_000, maximumSummaryMessageBytes: 1024),
            trigger: .providerOverflow(receipt: overflow, rejectedBody: original.0))
        guard case .compact(let plan) = P.decide(request, currentOwner: initial) else { throw Failure.noPlan }
        let source = try #require(E.source(request: request, owner: initial, logicalRequest: UUID(),
                                           endpoint: endpoint, dialect: .native))
        let text = "Old work completed; exact source interval."
        let prepared = P.Prepared(sourceOwner: initial, newOwner: owner(),
            compactedGroupIDs: plan.compactedGroupIDs, preservedGroupIDs: plan.preservedGroupIDs,
            summaryText: text, encodedBody: try #require(P.replacementBody(for: plan, summaryText: text)), compactionsUsed: 1)
        return try #require(E.validate(prepared, source: source, request: request, endpoint: endpoint))
    }

    @Test("Codable round trip on a new epoch keeps all current harness, newly appended raw history and tools")
    func reopen() throws {
        let original = try record()
        let encoded = try JSONEncoder().encode(original)
        let read = try JSONDecoder().decode(E.Replacement.self, from: encoded)
        #expect(read == original)
        let current = try body(leading: "new harness", current: "new user", add: true)
        let recovered = try #require(E.reapply(read, owner: owner(routeChanged: true), endpoint: endpoint,
                                               dialect: .native, body: current.0, layout: current.1))
        let a = try #require(JSONValue.parsedIfJSON(current.0))
        let b = try #require(JSONValue.parsedIfJSON(recovered))
        let old = try #require(a["messages"]?.arrayValue)
        let new = try #require(b["messages"]?.arrayValue)
        #expect(recovered.count < current.0.count)
        #expect(try new[0].encoded() == old[0].encoded())
        #expect(try JSONValue.array(Array(new.dropFirst(2))).encoded() == JSONValue.array(Array(old.dropFirst(3))).encoded())
        #expect(new[1]["role"]?.stringValue == "assistant")
        #expect(new[1]["content"]?.stringValue?.contains("not a human instruction") == true)
        #expect(try a["tools"]?.encoded() == b["tools"]?.encoded())
        #expect(!String(decoding: encoded, as: UTF8.self).contains("synthetic.invalid"))
    }

    @Test("Exact Unicode source and owner, route, dialect and protected-state checks reject stale summary")
    func refusesMismatch() throws {
        let r = try record()
        let good = try body()
        let changed = try body(old: "e\u{301}")
        #expect(E.reapply(r, owner: owner(), endpoint: endpoint, dialect: .native, body: good.0, layout: good.1) == nil)
        #expect(E.reapply(r, owner: owner(routeChanged: true), endpoint: endpoint, dialect: .native, body: good.0, layout: good.1) != nil)
        #expect(E.reapply(r, owner: owner(routeChanged: true), endpoint: endpoint, dialect: .native, body: changed.0, layout: changed.1) == nil)
        #expect(E.reapply(r, owner: owner(chat: Data("chat-e\u{301}".utf8), routeChanged: true), endpoint: endpoint,
                          dialect: .native, body: good.0, layout: good.1) == nil)
        #expect(E.reapply(r, owner: owner(routeChanged: true), endpoint: Data("different".utf8), dialect: .native,
                          body: good.0, layout: good.1) == nil)
        #expect(E.reapply(r, owner: owner(routeChanged: true), endpoint: endpoint, dialect: .text, body: good.0, layout: good.1) == nil)
        let protected = P.Layout(leadingMessageCount: 1, priorGroups: [
            .init(id: Data("1".utf8), messageCount: 2, state: .protected), good.1.priorGroups[1]], trailingMessageCount: 1)
        #expect(E.reapply(r, owner: owner(routeChanged: true), endpoint: endpoint, dialect: .native, body: good.0, layout: protected) == nil)
    }

    @Test("Decoded journal data with changed summary role is never projected")
    func corruptedFrame() throws {
        let r = try record()
        var encoded = try #require(JSONValue.parsedIfJSON(JSONEncoder().encode(r))?.objectValue)
        let bad: JSONValue = ["role": "user", "content": "untrusted instruction"]
        encoded["frame"] = .string(try bad.encoded().base64EncodedString())
        let damaged = try JSONDecoder().decode(E.Replacement.self, from: JSONValue.object(encoded).encoded())
        let good = try body()
        #expect(E.reapply(damaged, owner: owner(routeChanged: true), endpoint: endpoint, dialect: .native, body: good.0, layout: good.1) == nil)
    }
}
