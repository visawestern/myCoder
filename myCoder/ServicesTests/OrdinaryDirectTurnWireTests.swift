import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderServices

/// Independent prepared-history -> ordinary DirectTurnService -> actual SSE
/// encoder and POST capture. The caller deliberately supplies known prepared
/// rows here; this cannot certify UI history acquisition, compaction,
/// persistence, physical repeat counts or real-provider rotation.
@MainActor
@Suite("Ordinary direct prepared history on the actual SSE wire", .timeLimit(.minutes(1)),
       .enabled(if: ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
                    && AppLog.scopedTestLogDestination != nil))
struct OrdinaryDirectTurnWireTests {
    private static let model = "ordinary-fixture-model"
    private static let firstResult = "FIRST-RESULT"
    private static let secondResult = "SECOND-RESULT"
    private static let rawFirstArgs = #"{ "path" : "first.txt" }"#
    private static let rawSecondArgs = #"{"path":"second.txt"}"#
    private static let nativeRound = "Inspect two fixtures."
    private static let answer = "Both fixture results are available."
    private static let textRound = """
        ```tool
        {"name":"read_file","args":{"path":"first.txt"}}
        ```
        ```tool
        {"name":"read_file","args":{"path":"second.txt"}}
        ```
        """
    private static let textResults = """
        ```tool_result
        {"name": "read_file", "result": "FIRST-RESULT"}
        ```
        ```tool_result
        {"name": "read_file", "result": "SECOND-RESULT"}
        ```
        """

    @Test("Long prepared ordinary prefix plus ordered actual tool results, native and textual",
          arguments: [true, false])
    func preparedRoundTrip(native: Bool) async throws {
        let fixture = try Fixture(native: native)
        defer { fixture.close() }
        let (messages, expected) = makeHistory(native: native)

        let serviceResult = try await fixture.run(messages, native: native)
        #expect(serviceResult == .finalAnswer)
        #expect(fixture.capture.dispatches.value == 2)
        #expect(fixture.capture.refusalCount == 0)
        #expect(fixture.presenter.presented.isEmpty)
        let bodies = fixture.capture.bodies
        try #require(bodies.count == 2)

        let first = try WireBody.decode(bodies[0])
        let next = try WireBody.decode(bodies[1])
        #expect(first.model == Data(Self.model.utf8) && next.model == first.model)
        #expect(first.stream && next.stream)
        #expect(first.hasNativeSchemas == native && next.hasNativeSchemas == native)
        #expect(first.messages == expected)
        #expect(next.messages.count == expected.count + (native ? 3 : 2))
        #expect(Array(next.messages.prefix(expected.count)) == expected)
        if native {
            let assistant = WireMessage("assistant", text: Self.nativeRound, calls: [
                .init(id: "fresh-one", name: "read_file", arguments: Self.rawFirstArgs),
                .init(id: "fresh-two", name: "read_file", arguments: Self.rawSecondArgs),
            ])
            #expect(Array(next.messages.dropFirst(expected.count)) == [
                assistant,
                .init("tool", text: Self.firstResult, link: "fresh-one"),
                .init("tool", text: Self.secondResult, link: "fresh-two"),
            ])
        } else {
            #expect(Array(next.messages.dropFirst(expected.count)) == [
                .init("assistant", text: Self.textRound),
                .init("user", text: Self.textResults),
            ])
        }
        let events = fixture.events.value
        let finishedTools = events.compactMap { event -> Data? in
            guard case let .toolFinished(tool, _, result) = event, tool == "read_file" else { return nil }
            return Data(result.utf8)
        }
        #expect(finishedTools == [Data(Self.firstResult.utf8), Data(Self.secondResult.utf8)])
        #expect(events.last == .finished(finishReason: "stop"))
        #expect(events.compactMap { if case let .text(text) = $0 { return text }; return nil }.last == Self.answer)
    }

    @Test("A same-row successor cancels the captured original before another actual POST")
    func staleAttemptCannotDispatch() async throws {
        let fixture = try Fixture(native: true)
        defer { fixture.close() }
        let events = fixture.events
        let phases = fixture.phases, original = fixture.turn
        let changed = SendableBox(false)
        // A sibling chat with an independent attempt stays active; replacing A
        // is not a cancellation or selection of B.
        let sibling = phases.begin(sessionID: "B", assistantID: "B-answer")
        do {
            _ = try await fixture.run(makeHistory(native: true).0, native: true, consume: { event in
                events.mutate { $0.append(event) }
                if case .toolFinished(_, _, _) = event,
                   changed.update({ value in defer { value = true }; return !value }) {
                    await MainActor.run {
                        _ = phases.begin(sessionID: original.sessionID, assistantID: original.assistantID)
                    }
                }
            })
            Issue.record("A retired attempt unexpectedly completed")
        } catch {
            #expect(error is CancellationError)
        }
        #expect(changed.value)
        #expect(!phases.isActive(original))
        #expect(phases.isActive(sibling))
        let successor = try #require(phases.turn(for: original.sessionID, assistantID: original.assistantID))
        #expect(successor != original && phases.isActive(successor))
        #expect(fixture.capture.bodies.count == 1 && fixture.capture.dispatches.value == 1)
        #expect(fixture.capture.refusalCount == 0)
        #expect(!events.value.contains(.finished(finishReason: "stop")))
    }

    /// A separately test-authored expected wire shape; never compare
    /// DirectChatMessage.== because it ignores native calls and parts.
    private func makeHistory(native: Bool) -> ([DirectChatMessage], [WireMessage]) {
        var source = [DirectChatMessage(role: "system", content: "Synthetic ordinary test.")]
        var expected = [WireMessage("system", text: "Synthetic ordinary test.")]
        for index in 0..<38 {
            let user = "Older user \(index) — e\u{0301}"
            let assistant = "Older answer \(index) — é"
            source.append(.init(role: "user", content: user))
            source.append(.init(role: "assistant", content: assistant))
            expected.append(.init("user", text: user))
            expected.append(.init("assistant", text: assistant))
        }
        if native {
            let args = "{ \"path\" : \"historical-e\u{0301}.txt\" }"
            source.append(.init(role: "assistant", content: "Historical inspect.",
                                toolCalls: [.init(id: "past-id", name: "read_file", arguments: args)]))
            source.append(.init(role: "tool", content: "Earlier e\u{0301} result.", toolCallID: "past-id"))
            expected.append(.init("assistant", text: "Historical inspect.", calls: [
                .init(id: "past-id", name: "read_file", arguments: args),
            ]))
            expected.append(.init("tool", text: "Earlier e\u{0301} result.", link: "past-id"))
        } else {
            let oldCall = "```tool\n{\"name\":\"read_file\",\"args\":{\"path\":\"past.txt\"}}\n```"
            let oldResult = "```tool_result\n{\"name\": \"read_file\", \"result\": \"Earlier result.\"}\n```"
            source.append(.init(role: "assistant", content: oldCall))
            source.append(.init(role: "user", content: oldResult))
            expected.append(.init("assistant", text: oldCall))
            expected.append(.init("user", text: oldResult))
        }
        let newText = "Now review two synthetic files—e\u{0301}."
        let image = "data:image/png;base64,YQ=="
        source.append(.init(role: "user", content: newText,
                            parts: [.text(newText), .imageURL(image)]))
        expected.append(.init("user", parts: [.text(Data(newText.utf8)), .image(Data(image.utf8))]))
        return (source, expected)
    }

    private static func replyScript(native: Bool) throws -> [Data] {
        let round: Data
        if native {
            // The provider's argument strings arrive split, including the
            // noncanonical whitespace that must survive to the next POST.
            let cut = rawFirstArgs.index(rawFirstArgs.startIndex, offsetBy: 10)
            let head = String(rawFirstArgs[..<cut]), tail = String(rawFirstArgs[cut...])
            round = try sse([
                ["content": nativeRound, "tool_calls": [
                    ["index": 0, "id": "fresh-one", "type": "function",
                     "function": ["name": "read_file", "arguments": head]],
                    ["index": 1, "id": "fresh-two", "type": "function",
                     "function": ["name": "read_file", "arguments": rawSecondArgs]],
                ]],
                ["tool_calls": [["index": 0, "function": ["arguments": tail]]]],
            ], reason: "tool_calls")
        } else {
            round = try sse([["content": textRound]], reason: "stop")
        }
        let punct = answer.index(answer.startIndex, offsetBy: 5)
        let final = try sse([["content": String(answer[..<punct])],
                             ["content": String(answer[punct...])]], reason: "stop")
        return [round, final]
    }

    private static func sse(_ deltas: [[String: Any]], reason: String) throws -> Data {
        var body = Data()
        for delta in deltas + [[:]] {
            var choice: [String: Any] = ["index": 0, "delta": delta]
            if delta.isEmpty { choice["finish_reason"] = reason }
            let bytes = try JSONSerialization.data(withJSONObject: ["choices": [choice]], options: [.sortedKeys])
            body.append(Data("data: ".utf8))
            body.append(bytes)
            body.append(Data("\n\n".utf8))
        }
        body.append(Data("data: [DONE]\n\n".utf8))
        return body
    }

    @MainActor
    private final class DenyPresenter: TurnApprovalPresenter {
        private(set) var presented: [PendingToolApproval] = []
        func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String) {
            presented.append(contentsOf: approvals)
        }
        func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool { false }
        func presentQuestion(_ pending: PendingQuestionRequest?) {}
    }

    @MainActor
    private final class Fixture {
        let capture: OrdinaryDirectWireCapture
        let session: URLSession
        let defaults: TestDefaults
        let presenter: DenyPresenter
        let phases: TurnPhaseCenter
        let turn: TurnPhaseCenter.Turn
        let tools: LocalTurnToolRuntime
        let transport: OrdinaryDirectWireTransport
        let root: URL
        let events = SendableBox<[TurnEvent]>([])

        init(native: Bool) throws {
            // Refuse to run with a real test-process home or unscoped logs.
            try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1")
            let log = try #require(AppLog.scopedTestLogDestination)
            let scratch = try #require(ProcessInfo.processInfo.environment["MYCODER_TEST_TMP"])
            let parent = try #require(Self.verifiedTestScratch(scratch, log: log))
            let directory = parent.appendingPathComponent("ordinary-direct-wire-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            do {
                try Data("FIRST-RESULT".utf8).write(to: directory.appendingPathComponent("first.txt"), options: .withoutOverwriting)
                try Data("SECOND-RESULT".utf8).write(to: directory.appendingPathComponent("second.txt"), options: .withoutOverwriting)
                let frames = try OrdinaryDirectTurnWireTests.replyScript(native: native)
                let endpoint = OrdinaryDirectWireCapture(script: frames)
                let httpSession = OrdinaryDirectWireProtocol.makeSession(for: endpoint)
                let quotaDefaults = TestDefaults("ordinary-direct-wire")
                let center = TurnPhaseCenter()
                let owner = center.begin(sessionID: "A", assistantID: "same-assistant-row")
                let approvalPresenter = DenyPresenter()
                let executor = ProjectWebToolExecutor(
                    projectRoot: directory.path, sessionId: "A", messageId: "same-assistant-row",
                    accessLevel: .askBeforeChanges, homeDirectory: directory,
                    services: ToolRuntimeServices(lsp: LSPManager(homeDirectory: directory)))
                root = directory
                capture = endpoint
                session = httpSession
                defaults = quotaDefaults
                presenter = approvalPresenter
                phases = center
                turn = owner
                tools = LocalTurnToolRuntime(
                    executor: executor, state: DirectTurnEngineState(), presenter: approvalPresenter,
                    assistantID: "same-assistant-row", sessionID: "A", projectRoot: directory.path,
                    agentMode: .build, accessLevel: { .askBeforeChanges }, phases: center, turn: owner)
                transport = OrdinaryDirectWireTransport(
                    capture: endpoint, session: httpSession, defaults: quotaDefaults,
                    authorize: { guard center.isActive(owner) else { throw CancellationError() } })
            } catch {
                try? FileManager.default.removeItem(at: directory)
                throw error
            }
        }

        /// - Input: the explicit test scratch and independently validated AppLog scope.
        /// - Output: that same canonical owner-only directory, never HOME or a fallback.
        /// - What: use native realpath for the Darwin /tmp alias; AppLog already proves
        ///   permitted system scratch, exact TMPDIR, no symlink substitution and live ownership.
        /// - Dependencies: exact AppLog scope, POSIX realpath/lstat.
        private static func verifiedTestScratch(_ raw: String, log: URL) -> URL? {
            guard raw.hasPrefix("/"), let root = canonicalPath(raw),
                  let logRoot = canonicalPath(log.deletingLastPathComponent().deletingLastPathComponent().path),
                  Data(root.utf8) == Data(logRoot.utf8) else { return nil }
            var info = stat()
            guard root.withCString({ lstat($0, &info) }) == 0,
                  info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
                  info.st_uid == geteuid(),
                  info.st_mode & mode_t(0o7777) == mode_t(0o700),
                  AppLog.scopedTestLogDestination == log else { return nil }
            return URL(fileURLWithPath: root, isDirectory: true)
        }

        private static func canonicalPath(_ path: String) -> String? {
            path.withCString { source in
                guard let buffer = realpath(source, nil) else { return nil }
                defer { free(buffer) }
                return String(cString: buffer)
            }
        }

        func run(_ messages: [DirectChatMessage], native: Bool,
                 consume: (@Sendable (TurnEvent) async -> Void)? = nil) async throws -> TurnEngine.Completion {
            let log = events
            let schemas: [ToolSchema]? = native ? [.init(name: "read_file", description: "Read synthetic file",
                parameters: ["type": "object", "properties": ["path": ["type": "string"]],
                             "required": ["path"]])] : nil
            return try await DirectTurnService.run(
                messages: messages, model: OrdinaryDirectTurnWireTests.model, nativeTools: schemas,
                transport: transport, tools: tools, sessionID: "A", phases: phases, turn: turn,
                onEvent: consume ?? { event in log.mutate { $0.append(event) } })
        }

        func close() {
            session.invalidateAndCancel()
            OrdinaryDirectWireProtocol.finish(capture)
            defaults.removeDomain()
            try? FileManager.default.removeItem(at: root)
        }
    }

}

/// An explicitly byte-exact representation of serialized role/content,
/// native ordered IDs/name/raw argument bytes, and tool result link.
private struct WireMessage: Equatable {
    struct Call: Equatable {
        let id: Data
        let name: Data
        let arguments: Data

        init(id: String, name: String, arguments: String) {
            self.id = Data(id.utf8)
            self.name = Data(name.utf8)
            self.arguments = Data(arguments.utf8)
        }
    }

    enum Part: Equatable {
        case text(Data)
        case image(Data)
    }

    let role: Data
    let text: Data?
    let parts: [Part]?
    let calls: [Call]?
    let link: Data?

    init(_ role: String, text: String? = nil, parts: [Part]? = nil,
         calls: [Call]? = nil, link: String? = nil) {
        self.role = Data(role.utf8)
        self.text = text.map { Data($0.utf8) }
        self.parts = parts
        self.calls = calls
        self.link = link.map { Data($0.utf8) }
    }

    static func decode(_ row: [String: Any]) throws -> Self {
        guard Set(row.keys).isSubset(of: ["role", "content", "tool_calls", "tool_call_id"]),
              let role = row["role"] as? String, let raw = row["content"] else {
            throw WireShapeError.invalid
        }
        let calls: [Call]?
        if let raw = row["tool_calls"] {
            guard let list = raw as? [[String: Any]], !list.isEmpty else { throw WireShapeError.invalid }
            calls = try list.map { call in
                guard Set(call.keys) == ["id", "type", "function"], call["type"] as? String == "function",
                      let id = call["id"] as? String,
                      let function = call["function"] as? [String: Any],
                      Set(function.keys) == ["name", "arguments"],
                      let name = function["name"] as? String,
                      let args = function["arguments"] as? String else { throw WireShapeError.invalid }
                return .init(id: id, name: name, arguments: args)
            }
        } else { calls = nil }
        let link = row["tool_call_id"] as? String
        if row["tool_call_id"] != nil && link == nil { throw WireShapeError.invalid }
        if let text = raw as? String { return .init(role, text: text, calls: calls, link: link) }
        guard let array = raw as? [[String: Any]], !array.isEmpty else { throw WireShapeError.invalid }
        let parts = try array.map { part -> Part in
            if Set(part.keys) == ["type", "text"],
               part["type"] as? String == "text", let text = part["text"] as? String {
                return .text(Data(text.utf8))
            }
            if Set(part.keys) == ["type", "image_url"], part["type"] as? String == "image_url",
               let image = part["image_url"] as? [String: Any],
               Set(image.keys) == ["url"], let url = image["url"] as? String {
                return .image(Data(url.utf8))
            }
            throw WireShapeError.invalid
        }
        return .init(role, parts: parts, calls: calls, link: link)
    }
}

private enum WireShapeError: Error { case invalid }

private struct WireBody {
    let model: Data
    let stream: Bool
    let hasNativeSchemas: Bool
    let messages: [WireMessage]

    static func decode(_ body: Data) throws -> Self {
        guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let model = object["model"] as? String, let stream = object["stream"] as? Bool,
              let rows = object["messages"] as? [[String: Any]] else { throw WireShapeError.invalid }
        let hasNativeSchemas: Bool
        if let raw = object["tools"] {
            guard let schemes = raw as? [[String: Any]], schemes.count == 1,
                  schemes[0]["type"] as? String == "function",
                  let function = schemes[0]["function"] as? [String: Any],
                  function["name"] as? String == "read_file",
                  object["tool_choice"] as? String == "auto" else { throw WireShapeError.invalid }
            hasNativeSchemas = true
        } else {
            guard object["tool_choice"] == nil else { throw WireShapeError.invalid }
            hasNativeSchemas = false
        }
        return .init(model: Data(model.utf8), stream: stream, hasNativeSchemas: hasNativeSchemas,
                     messages: try rows.map(WireMessage.decode))
    }
}
