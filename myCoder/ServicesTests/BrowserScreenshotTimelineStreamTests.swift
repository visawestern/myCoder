import Foundation
import Darwin
import Testing
import MyCoderCore
import MyCoderServices
@testable import MyCoderStorage

/// The production Direct turn display reducer and persisted/decoded chat
/// parts. The three PNGs are synthetic pixels; no browser, screenshot API,
/// shell, provider, AppState or user database is involved.
@MainActor
@Suite("Direct browser receipt timeline", .serialized, .timeLimit(.minutes(1)))
struct BrowserScreenshotTimelineStreamTests {
    private static let a = "caf\u{00E9}"
    private static let b = "cafe\u{0301}"
    private static let pngA = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGPQTTkBAAIbAVr5wGV1AAAAAElFTkSuQmCC"
    private static let pngB = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGOIluADAAFTAILlgRP9AAAAAElFTkSuQmCC"
    private static let pngC = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNoPeEPAANyAZ3+sHrrAAAAAElFTkSuQmCC"

    private enum Receipt: Equatable {
        case call(id: Data, name: String, args: String, result: String?)
        case image(data: String, mime: String)
        case text(String)
        case unknown
    }

    private func result(_ png: String) -> String {
        "<untrusted>Synthetic page text\n</untrusted>\nATTACHED_IMAGE:image/png:" + png
    }

    private func call(_ id: String, _ args: String, result: String?, tool: String = "browser_fetch") -> Receipt {
        .call(id: Data(id.utf8), name: tool, args: args, result: result)
    }

    private func image(_ png: String) -> Receipt { .image(data: png, mime: "image/png") }

    private func receipt(_ part: MessagePartContent) -> Receipt {
        switch part {
        case .toolCall(let name, let args, let result, let id?):
            return .call(id: Data(id.utf8), name: name, args: args, result: result)
        case .image(let data, let mime): return .image(data: data, mime: mime)
        case .text(let text): return .text(text)
        default: return .unknown
        }
    }

    private func renderedReceipt(_ message: Message) throws -> [Receipt] {
        let timeline = try #require(MessageDisplayLogic.browserScreenshotTimeline(message))
        return timeline.flatMap { segment in
            switch segment {
            case .toolCalls(let steps):
                return steps.map {
                    call($0.callID ?? "", $0.args, result: $0.result, tool: $0.name)
                }
            case .part(let part): return [receipt(part)]
            default: return [.unknown]
            }
        }
    }

    @Test("Actual receipts finish out of order, distinguish exact IDs and ignore terminal replay")
    func interleavedBytesAndTerminalReplay() throws {
        let state = DirectTurnEngineState()
        let a = Self.a, b = Self.b, rA = result(Self.pngA), rB = result(Self.pngB), rC = result(Self.pngC)
        #expect(a == b && Data(a.utf8) != Data(b.utf8))
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: "A", callID: a))
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: "B", callID: b))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: b, result: rB))
        #expect(state.timelineParts.map(receipt) == [
            call(a, "A", result: nil), call(b, "B", result: rB), image(Self.pngB)
        ])
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: a, result: rA))
        let both = [call(a, "A", result: rA), image(Self.pngA), call(b, "B", result: rB), image(Self.pngB)]
        #expect(state.timelineParts.map(receipt) == both)
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: a, result: rA))
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: b, result: rC))
        #expect(state.timelineParts.map(receipt) == both)
        // A genuinely new explicit start is another occurrence; its result
        // attaches only beside the newly appended row, not the old exact ID.
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: "A again", callID: a))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: a, result: rC))
        let all = both + [call(a, "A again", result: rC), image(Self.pngC)]
        #expect(state.timelineParts.map(receipt) == all)
        let message = Message(role: .assistant, content: "Final answer",
            parts: AssistantTurnPartsLogic.directTimelineParts(timeline: state.timelineParts, answer: "Final answer"))
        #expect(try renderedReceipt(message) == all + [.text("Final answer")])
    }

    @Test("Overlapping same-byte starts do not manufacture one screenshot receipt")
    func ambiguousOverlappingOccurrence() {
        let state = DirectTurnEngineState()
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "first", callID: "same"))
        #expect(!state.beginDisplayTool(tool: "browser_fetch", args: "second", callID: "same"))
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: "same", result: result(Self.pngA)))
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: "same", result: result(Self.pngB)))
        #expect(state.timelineParts.map(receipt) == [
            call("same", "first", result: DirectTurnEngineState.ambiguousDisplayResultNotice)
        ])
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "pending", callID: "overlap"))
        #expect(!state.beginDisplayTool(tool: "browser_fetch", args: "other pending", callID: "overlap"))
        state.settlePendingDisplayTools(result: "not executed: stopped")
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: "overlap", result: result(Self.pngA)))
        #expect(state.timelineParts.map(receipt) == [
            call("same", "first", result: DirectTurnEngineState.ambiguousDisplayResultNotice),
            call("overlap", "pending", result: DirectTurnEngineState.ambiguousDisplayResultNotice)
        ])
    }

    @Test("Denied/no-start, wrong tool and invalid tail never gain browser images")
    func noUnownedOrMalformedScreenshot() {
        let state = DirectTurnEngineState(), valid = result(Self.pngA)
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: "denied", result: "denied by owner"))
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: "no-start", result: valid))
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "invalid", callID: "broken"))
        let malformed = "ATTACHED_IMAGE:image/png:YWJj"
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: "broken", result: malformed))
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: "broken", result: valid))
        #expect(state.beginDisplayTool(tool: "run_command", args: "nonbrowser", callID: "other"))
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: "other", result: valid))
        #expect(state.finishDisplayTool(tool: "run_command", callID: "other", result: valid))
        #expect(state.timelineParts.map(receipt) == [
            call("denied", "", result: "denied by owner"), call("no-start", "", result: valid),
            call("broken", "invalid", result: malformed),
            call("other", "nonbrowser", result: valid, tool: "run_command")
        ])
    }

    @Test("Cancellation and limit settlement update just the pending exact occurrence")
    func pendingSettlementDoesNotReplaceCompletedImages() {
        let state = DirectTurnEngineState(), rA = result(Self.pngA)
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "A", callID: Self.a))
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "B", callID: Self.b))
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: Self.a, result: rA))
        state.settlePendingDisplayTools(result: "not executed: stopped")
        #expect(state.timelineParts.map(receipt) == [
            call(Self.a, "A", result: rA), image(Self.pngA), call(Self.b, "B", result: "not executed: stopped")
        ])
        let stopped = [call(Self.a, "A", result: rA), image(Self.pngA),
                       call(Self.b, "B", result: "not executed: stopped")]
        state.settlePendingDisplayTools(result: "not executed: tool limit")
        let rB = result(Self.pngB)
        #expect(!state.finishDisplayTool(tool: "browser_fetch", callID: Self.b, result: rB))
        #expect(state.timelineParts.map(receipt) == stopped)
        #expect(state.beginDisplayTool(tool: "browser_fetch", args: "B new", callID: Self.b))
        #expect(state.finishDisplayTool(tool: "browser_fetch", callID: Self.b, result: rB))
        #expect(state.timelineParts.map(receipt) == stopped + [call(Self.b, "B new", result: rB), image(Self.pngB)])
    }

    @Test("Actual streaming state resave/reopen preserves both assistant screenshot placements and foreign chat")
    func persistedAssistantTimelineAfterOutOfOrderStreaming() throws {
        let env = ProcessInfo.processInfo.environment
        try #require(env["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        // This fixture uses only its explicit database root, not Foundation's
        // possibly unrelated Darwin temporary/home aliases.
        let raw = try #require(env["MYCODER_TEST_TMP"])
        let components = raw.split(separator: "/")
        try #require(raw.hasPrefix("/") && !raw.utf8.contains(0) && !components.isEmpty
            && !components.contains(".") && !components.contains(".."))
        let input = "/" + components.joined(separator: "/")
        let spelling = input.hasPrefix("/tmp/") || input.hasPrefix("/var/folders/") ? "/private" + input : input
        try #require(spelling.hasPrefix("/private/tmp/") || spelling.hasPrefix("/private/var/folders/"))
        let resolved = try #require(spelling.withCString { realpath($0, nil) })
        defer { free(resolved) }
        try #require(String(cString: resolved) == spelling)
        var info = stat()
        try #require(spelling.withCString { lstat($0, &info) } == 0)
        try #require(getuid() != 0 && getuid() == geteuid() && info.st_uid == geteuid())
        try #require(info.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
            && info.st_mode & mode_t(0o7777) == mode_t(0o700))
        // AppLog is silent in an unscoped test process. If it did establish
        // an isolated sink, require it to belong to this same declared root.
        if let log = AppLog.scopedTestLogDestination {
            let logRoot = log.deletingLastPathComponent().deletingLastPathComponent().path
            try #require(WebToolProtocolEmulator.resolvedPath(logRoot) == spelling)
        }
        let root = URL(fileURLWithPath: spelling, isDirectory: true)
            .appendingPathComponent("browser-display-stream-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                 attributes: [.posixPermissions: 0o700])
        defer {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Could not remove private synthetic timeline fixture: \(error)") }
        }
        let databaseURL = root.appendingPathComponent("timeline.sqlite")
        let state = DirectTurnEngineState(), other = DirectTurnEngineState()
        let rA = result(Self.pngA), rB = result(Self.pngB), rC = result(Self.pngC)
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: "A", callID: Self.a))
        try #require(state.beginDisplayTool(tool: "browser_fetch", args: "B", callID: Self.b))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: Self.b, result: rB))
        try #require(other.beginDisplayTool(tool: "browser_fetch", args: "foreign", callID: Self.a))
        try #require(other.finishDisplayTool(tool: "browser_fetch", callID: Self.a, result: rC))

        let writer = DatabaseManager(preparingAt: databaseURL)
        defer { writer.disconnectForReset() }
        try #require(writer.startupReadReceipt != nil)
        let bridge = DatabaseBridge(db: writer, projectHomeDirectory: root)
        try writer.insertSession(id: "chat-a", projectId: ChatSession.standaloneProjectKey,
                                 title: "Synthetic A", directory: root.path)
        try writer.insertSession(id: "chat-b", projectId: ChatSession.standaloneProjectKey,
                                 title: "Synthetic B", directory: root.path)
        let foreign = Message(id: "reply-b", role: .assistant, content: "", parts: other.timelineParts, isFinished: true)
        try #require(bridge.saveMessageReportingFailure(foreign, sessionId: "chat-b"))
        let streamed = Message(id: "reply-a", role: .assistant, content: "", parts: state.timelineParts,
                               isFinished: false)
        try #require(bridge.saveMessageReportingFailure(streamed, sessionId: "chat-a"))
        try #require(state.finishDisplayTool(tool: "browser_fetch", callID: Self.a, result: rA))
        let final = Message(id: "reply-a", role: .assistant, content: "Final answer",
            parts: AssistantTurnPartsLogic.directTimelineParts(timeline: state.timelineParts, answer: "Final answer"),
            isFinished: true)
        try #require(bridge.saveMessageReportingFailure(final, sessionId: "chat-a"))
        writer.disconnectForReset()
        #expect(writer.startupReadReceipt == nil)

        let reader = DatabaseManager(preparingAt: databaseURL)
        defer { reader.disconnectForReset() }
        try #require(reader.startupReadReceipt != nil)
        let reopened = DatabaseBridge(db: reader, projectHomeDirectory: root)
        let primary = try #require(reopened.loadMessagesFull(sessionId: "chat-a").first)
        let untouched = try #require(reopened.loadMessagesFull(sessionId: "chat-b").first)
        let expected = [call(Self.a, "A", result: rA), image(Self.pngA),
                        call(Self.b, "B", result: rB), image(Self.pngB), .text("Final answer")]
        let preserved = [call(Self.a, "foreign", result: rC), image(Self.pngC)]
        #expect(primary.id == "reply-a" && primary.role == .assistant)
        #expect(untouched.id == "reply-b" && untouched.role == .assistant)
        #expect(primary.parts.map(receipt) == expected)
        #expect(untouched.parts.map(receipt) == preserved)
        #expect(try renderedReceipt(primary) == expected)
        #expect(try renderedReceipt(untouched) == preserved)
    }
}
