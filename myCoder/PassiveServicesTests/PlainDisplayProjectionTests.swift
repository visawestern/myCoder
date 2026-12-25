import Foundation
import Testing
import MyCoderCore
import MyCoderServices

@Suite("Passive feed projection identity and original-pipeline parity")
struct PlainDisplayProjectionTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    // Keep the original full pipeline in the test as the semantic oracle.
    private func reference(_ source: [Message]) -> [Message] {
        let merged = MessageDisplayLogic.mergeConsecutiveThinkingOnly(source)
        let folded = MessageDisplayLogic.foldThinkingIntoFollowingReply(merged)
        let consolidated = MessageDisplayLogic.consolidateReasoningByTurn(folded)
        return consolidated.filter { MessageDisplayLogic.shouldDisplay($0, in: consolidated) }
    }

    @Test("Ordinary text retains exact rows and existing array storage", arguments: [11, 103])
    func unchangedPlainRows(rowCount: Int) throws {
        let source = (0..<rowCount).map { index in
            Message(id: "row-\(index)", serverID: "db-\(index)",
                    role: index.isMultiple(of: 2) ? .user : .assistant,
                    content: "  Текст \(index) 👩🏽‍💻\n", agentName: "Fixture",
                    parts: [.text("  Текст \(index) 👩🏽‍💻\n")],
                    isFinished: true, rawResponses: ["fixture-\(index)"],
                    contextSummary: "sample", timestamp: start.addingTimeInterval(Double(index * 6)))
        }
        let expected = reference(source)
        let feed = ChatFeedRenderLogic.snapshot(from: source)
        try compareRows(feed.messages, expected)
        #expect(feed.pairKeys == ChatPairIndexLogic.pairKeys(for: expected))
        #expect(feed.lastMessageID == expected.last?.id)
        #expect(feed.separators.first == .some(nil))
        #expect(feed.separators.dropFirst().allSatisfy { $0 != nil })
        // Real allocation contract, not a wall-clock or visible-window claim:
        // while both immutable arrays are alive, the projection reuses storage.
        let sameStorage = source.withUnsafeBufferPointer { input in
            feed.messages.withUnsafeBufferPointer { projected in
                input.baseAddress == projected.baseAddress
            }
        }
        #expect(sameStorage)
    }

    @Test("Reasoning, shell, streaming, and every non-text control part preserve the slow pipeline")
    func exceptionalShapes() throws {
        let controlParts: [MessagePartContent] = [
            .stepStart, .toolCall(name: "fixture", args: "{\"sample\":1}", result: "result", callID: "call-1"),
            .stepFinish, .image(base64: "AA==", mimeType: "image/png"),
            .routeInfo(chips: ["sample"]), .orchestratorNote("note"),
            .compiledContext("fixture context"),
            .contextAssembly(ContextAssemblyReport(entries: [], summary: "fixture", durationMilliseconds: 42))
        ]
        let scenarios: [[Message]] = [
            [row("thinking", reasoning: "first", parts: [.reasoning("first"), .stepStart]),
             row("think-more", reasoning: "second", parts: [.reasoning("second")]),
             row("reply", content: "answer", parts: [.text("answer"), .stepFinish])],
            [row("first-reply", content: "one", reasoning: "earlier", parts: [.reasoning("earlier"), .text("one")]),
             row("next-reply", content: "two", reasoning: "later", parts: [.reasoning("later"), .text("two")])],
            [row("blank", content: " \n\t"), row("streaming-shell", streaming: true, finished: false),
             row("live", content: "partial", streaming: true, finished: false, parts: [.text("partial")])],
            [row("whitespace-part", content: " \n", parts: [.text(" \n")]),
             row("real-part", parts: [.text("actual text")]),
             row("blank-reasoning", content: "content", reasoning: " \n", parts: [.reasoning("")])],
            [row("pending", content: "unfinished", finished: false),
             row("interrupted", content: "partial", interrupted: true)],
            controlParts.enumerated().map { index, part in
                row("control-\(index)", content: "", parts: [part])
            },
            controlParts.enumerated().map { index, part in
                row("text-control-\(index)", content: "answer", parts: [.text("answer"), part])
            },
            [Message(id: "action", role: .assistant, content: "updated sample",
                     toolCalls: [ToolCall(name: "fixture", arguments: "{}", result: "result")],
                     action: .updated, files: [FileInfo(name: "sample.md", type: .markdown, path: "/fixture/sample.md")],
                     command: "fixture command label", tokensAdded: 2, tokensRemoved: 1,
                     isFinished: true, attachedImages: [ClipboardImage(base64: "AA==")],
                     pendingApprovalID: "approval", pendingApprovalTool: "fixture",
                     pendingApprovalMessage: "fixture question",
                     pendingApprovals: [PendingToolApproval(id: "approval", callID: "call-1", tool: "fixture",
                                                           message: "fixture question", createdAt: start)],
                     timestamp: start)]
        ]
        for (index, rows) in scenarios.enumerated() {
            // Adjacent ordinary rows ensure every exceptional row can still
            // interact with a real turn, not just an isolated singleton.
            let source = [Message(id: "user-\(index)", role: .user, content: "question", timestamp: start)]
                + rows
                + [Message(id: "last-user-\(index)", role: .user, content: "next", timestamp: start),
                   row("last-reply-\(index)", content: "other answer")]
            let expected = reference(source)
            let feed = ChatFeedRenderLogic.snapshot(from: source)
            try compareRows(feed.messages, expected)
            #expect(feed.pairKeys == ChatPairIndexLogic.pairKeys(for: expected))
            #expect(feed.lastMessageID == expected.last?.id)
        }
    }

    private func row(_ id: String, content: String = "", reasoning: String = "", streaming: Bool = false,
                     finished: Bool = true, interrupted: Bool = false, parts: [MessagePartContent] = []) -> Message {
        Message(id: id, role: .assistant, content: content, isStreaming: streaming, parts: parts,
                reasoning: reasoning, isFinished: finished, wasInterrupted: interrupted,
                reasoningStartedAt: reasoning.isEmpty ? nil : start,
                reasoningEndedAt: reasoning.isEmpty || streaming ? nil : start.addingTimeInterval(2),
                timestamp: start)
    }

    // Compare the actual content and structured portions: part IDs alone
    // omit e.g. tool result text. These fixtures contain no live providers.
    private func compareRows(_ actual: [Message], _ expected: [Message]) throws {
        try #require(actual.count == expected.count)
        for (lhs, rhs) in zip(actual, expected) {
            #expect(lhs.id == rhs.id)
            #expect(lhs.serverID == rhs.serverID)
            #expect(lhs.role == rhs.role)
            #expect(lhs.content == rhs.content)
            #expect(lhs.timestamp == rhs.timestamp)
            #expect(lhs.agentName == rhs.agentName)
            #expect(lhs.reasoning == rhs.reasoning)
            #expect(lhs.reasoningSegments == rhs.reasoningSegments)
            #expect(lhs.reasoningStartedAt == rhs.reasoningStartedAt)
            #expect(lhs.reasoningEndedAt == rhs.reasoningEndedAt)
            #expect(lhs.parts.map(PartValue.init) == rhs.parts.map(PartValue.init))
            #expect(lhs.action == rhs.action)
            #expect(lhs.command == rhs.command)
            #expect(lhs.tokensAdded == rhs.tokensAdded)
            #expect(lhs.tokensRemoved == rhs.tokensRemoved)
            #expect(lhs.isFinished == rhs.isFinished)
            #expect(lhs.wasInterrupted == rhs.wasInterrupted)
            #expect(lhs.isStreaming == rhs.isStreaming)
            #expect(lhs.isServeThinkingPlaceholder == rhs.isServeThinkingPlaceholder)
            #expect(lhs.files?.map(\.id) == rhs.files?.map(\.id))
            #expect(lhs.files?.map(\.name) == rhs.files?.map(\.name))
            #expect(lhs.files?.map(\.type) == rhs.files?.map(\.type))
            #expect(lhs.files?.map(\.path) == rhs.files?.map(\.path))
            #expect(lhs.toolCalls?.map(\.id) == rhs.toolCalls?.map(\.id))
            #expect(lhs.toolCalls?.map(\.name) == rhs.toolCalls?.map(\.name))
            #expect(lhs.toolCalls?.map(\.arguments) == rhs.toolCalls?.map(\.arguments))
            #expect(lhs.toolCalls?.map(\.result) == rhs.toolCalls?.map(\.result))
            #expect(lhs.attachedImages?.map(\.id) == rhs.attachedImages?.map(\.id))
            #expect(lhs.attachedImages?.map(\.base64) == rhs.attachedImages?.map(\.base64))
            #expect(lhs.attachedImages?.map(\.mimeType) == rhs.attachedImages?.map(\.mimeType))
            #expect(lhs.pendingApprovalID == rhs.pendingApprovalID)
            #expect(lhs.pendingApprovalMessage == rhs.pendingApprovalMessage)
            #expect(lhs.pendingApprovalTool == rhs.pendingApprovalTool)
            #expect(lhs.pendingApprovalIsDestructive == rhs.pendingApprovalIsDestructive)
            #expect(lhs.pendingApprovals == rhs.pendingApprovals)
            #expect(lhs.toolResultMeta == rhs.toolResultMeta)
            #expect(lhs.litePartRecordIDs == rhs.litePartRecordIDs)
            #expect(lhs.liteToolResultSnapshotID == rhs.liteToolResultSnapshotID)
            #expect(lhs.usage == rhs.usage)
            #expect(lhs.sendInfo == rhs.sendInfo)
            #expect(lhs.rawResponses == rhs.rawResponses)
            #expect(lhs.contextSummary == rhs.contextSummary)
        }
    }

    private enum PartValue: Equatable {
        case text(String), reasoning(String), tool(String, String, String?, String?)
        case start, finish, image(String, String), route([String]), note(String)
        case context(String), report(ContextAssemblyReport)

        init(_ part: MessagePartContent) {
            switch part {
            case .text(let text): self = .text(text)
            case .reasoning(let text): self = .reasoning(text)
            case .toolCall(let name, let args, let result, let id): self = .tool(name, args, result, id)
            case .stepStart: self = .start
            case .stepFinish: self = .finish
            case .image(let data, let type): self = .image(data, type)
            case .routeInfo(let chips): self = .route(chips)
            case .orchestratorNote(let text): self = .note(text)
            case .compiledContext(let text): self = .context(text)
            case .contextAssembly(let report): self = .report(report)
            }
        }
    }
}
