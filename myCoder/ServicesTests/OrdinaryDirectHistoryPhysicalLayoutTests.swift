import Foundation
import Testing
import MyCoderCore
@testable import MyCoderServices

private typealias Wire = OrdinaryWireHistory

@Suite("Ordinary physical chronology compaction layout")
struct OrdinaryDirectHistoryPhysicalLayoutTests {
    private func recorded(_ id: String, state: Wire.TurnState = .completed, events: [Wire.Event]) -> Wire.Item {
        .recorded(.init(owner: .init(sessionID: "chat", userID: id, assistantID: id + "-a", attemptID: UUID()),
                        state: state, events: events.enumerated().map { .init(ordinal: $0.offset, event: $0.element) }))
    }

    private func historical(_ id: String, _ role: Wire.HistoricalRole,
                            _ pieces: [Wire.HistoricalPiece], stopped: Bool = false) -> Wire.Item {
        .historical(.init(sessionID: "chat", rowID: id, role: role, pieces: pieces, wasInterrupted: stopped))
    }

    private func projected(_ items: [Wire.Item], dialect: Wire.Dialect = .native) throws -> Wire.ProjectedHistory {
        try Wire.projectWithLayout(items,
            currentUser: .init(sessionID: "chat", rowID: "current", content: .init("next")),
            systemPrompt: "harness", dialect: dialect)
    }

    private var call: Wire.Call {
        .init(id: "call-é", name: "inspect", arguments: #" { "x" : [null, true] } "#)
    }

    @Test func contiguousCompleteAndUnknownGroupsUseActualEmittedCounts() throws {
        let native = Wire.NativeBatch(assistant: .init(""), calls: [call],
                                      results: [.init(callID: call.id, kind: .observed, wireText: "")])
        let unknown = Wire.NativeBatch(assistant: .init("partial"), calls: [call], results: [],
                                       wireWasAppended: false)
        let items: [Wire.Item] = [
            historical("p-u", .user, [.content(.init("old"))]),
            historical("p-a", .assistant, [.content(.init("answer"))]),
            recorded("exact", events: [.user(.init("tool")), .native(native), .assistant(.init("done"))]),
            recorded("unposted", events: [.user(.init("pending")), .native(unknown), .assistant(.init("old final"))]),
            historical("a-u", .user, [.content(.init("archive"))]),
            historical("a-a", .assistant, [.tool(.init(name: "unplaced", recordedID: nil,
                recordedArguments: nil, recordedResult: nil)), .content(.init("done"))]),
            historical("new-u", .user, [.content(.init("latest"))]),
            historical("new-a", .assistant, [.content(.init("reply"))])
        ]
        let projection = try projected(items)
        #expect(projection.leadingMessageCount == 1)
        #expect(projection.priorGroups.map(\.id) == ["p-u", "exact", "unposted", "a-u", "new-u"].map { Data($0.utf8) })
        #expect(projection.priorGroups.map(\.messageCount) == [2, 4, 3, 3, 2])
        #expect(projection.priorGroups.map(\.state) == [.completed, .completed, .protected, .protected, .completed])
        let actual = projection.entries.map(\.message)
        #expect(actual.count == 16)
        let descriptor = OrdinaryDirectHistoryPhysicalLayout(projection: projection)
        let base = try #require(descriptor.layout(for: actual))
        #expect(base.trailingMessageCount == 1)
        let next = try #require(descriptor.layout(for: actual + [
            .init(role: "assistant", content: "", toolCalls: [call.nativeCall]),
            .init(role: "tool", content: "current tool result", toolCallID: call.id)
        ]))
        #expect(next.trailingMessageCount == 3)
        #expect(next.priorGroups == base.priorGroups)
    }

    @Test func onlyCompletePostedFeedbackAndActualTerminalRoundsCanBeCompacted() throws {
        let observation = Wire.HistoricalTool(name: "inspect", recordedID: "local",
                                               recordedArguments: "{}", recordedResult: "", resultKind: .observed)
        let posted = Wire.TextBatch(assistant: .init("call text"), observations: [observation], postedFeedback: "result")
        let unposted = Wire.TextBatch(assistant: .init("call text"), observations: [observation], postedFeedback: nil)
        let projection = try projected([
            recorded("posted", events: [.user(.init("old")), .emulated(posted), .assistant(.init("done"))]),
            recorded("pending", events: [.user(.init("old")), .emulated(unposted), .assistant(.init("done"))]),
            recorded("no-final", events: [.user(.init("old")), .emulated(posted)]),
            recorded("interrupted", state: .interrupted, events: [.user(.init("old")), .assistant(.init("partial"))])
        ], dialect: .text)
        #expect(projection.priorGroups.map(\.messageCount) == [4, 3, 3, 3])
        #expect(projection.priorGroups.map(\.state) == [.completed, .protected, .protected, .protected])
        #expect(projection.entries[3].provenance == .hostEmulation)
    }

    @Test func incompleteLegacyRowsAndUnknownLeadingDataAreNeverSynthesizedAsComplete() throws {
        let projection = try projected([
            historical("unknown", .system, [.content(.init("old summary"))]),
            historical("missing", .user, [.content(.init("question without answer"))]),
            historical("stop-u", .user, [.content(.init("request"))]),
            historical("stop-a", .assistant, [.content(.init("partial"))], stopped: true),
            historical("note-u", .user, [.content(.init("request"))]),
            historical("note-a", .assistant, [.storedNote(.init(kind: .unfinishedRow, text: nil))]),
            historical("amb-u", .user, [.content(.init("request"))]),
            historical("amb-a1", .assistant, [.content(.init("one"))]),
            historical("amb-a2", .assistant, [.content(.init("two"))])
        ])
        #expect(projection.priorGroups.map(\.state) == Array(repeating: .protected, count: 5))
        #expect(projection.entries.count == projection.priorGroups.reduce(2) { $0 + $1.messageCount })
    }

    @Test func nativeAndAttachmentAndUnicodePrefixMutationRefusesEvenWhenDisplayEqualityMatches() throws {
        let result = Wire.Result(callID: call.id, kind: .observed, wireText: "résultat")
        let native = Wire.NativeBatch(assistant: .init(""), calls: [call], results: [result])
        let projection = try projected([recorded("exact", events: [
            .user(.init("image", parts: [.text("image"), .imageURL("data:image/png;base64,QQ==")])),
            .native(native), .assistant(.init("done"))
        ])])
        let initial = projection.entries.map(\.message)
        let descriptor = OrdinaryDirectHistoryPhysicalLayout(projection: projection)
        #expect(descriptor.layout(for: initial) != nil)
        var mutated = initial
        mutated[1] = .init(role: "user", content: "image", parts: [.text("image"), .imageURL("data:image/png;base64,Qg==")])
        #expect(initial[1] == mutated[1])
        #expect(descriptor.layout(for: mutated) == nil)
        mutated = initial
        mutated[2] = .init(role: "assistant", content: "", toolCalls: [
            .init(id: call.id, name: call.name, arguments: #"{"x":[null,true]}"#)
        ])
        #expect(initial[2] == mutated[2])
        #expect(descriptor.layout(for: mutated) == nil)
        mutated = initial
        mutated[3] = .init(role: "tool", content: "résultat", toolCallID: "call-e\u{0301}")
        #expect(initial[3] == mutated[3])
        #expect(descriptor.layout(for: mutated) == nil)
        mutated = initial
        mutated.swapAt(4, 5)
        #expect(descriptor.layout(for: mutated) == nil)
        #expect(descriptor.layout(for: Array(initial.dropLast())) == nil)
    }
}
