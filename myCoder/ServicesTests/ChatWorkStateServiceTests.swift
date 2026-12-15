import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Work stage inference")
struct WorkStageLogicTests {

    @Test("read-only tools mean research")
    func readsAreResearch() {
        #expect(WorkStageLogic.stage(recentToolNames: ["grep", "read_file"]) == .research)
    }

    @Test("the newest meaningful call wins")
    func newestCallWins() {
        #expect(WorkStageLogic.stage(recentToolNames: ["read_file", "write_file"]) == .implement)
        #expect(WorkStageLogic.stage(recentToolNames: ["write_file", "run_command"]) == .test)
        #expect(WorkStageLogic.stage(recentToolNames: ["run_command", "git_status"]) == .review)
        #expect(WorkStageLogic.stage(recentToolNames: ["git_status", "git_commit"]) == .commit)
        #expect(WorkStageLogic.stage(recentToolNames: ["git_status", "git_push"]) == .commit)
    }

    @Test("unknown tools are skipped, empty means unknown")
    func unknownTools() {
        #expect(WorkStageLogic.stage(recentToolNames: []) == .unknown)
        #expect(WorkStageLogic.stage(recentToolNames: ["totally_new_tool"]) == .unknown)
        #expect(WorkStageLogic.stage(recentToolNames: ["totally_new_tool", "grep"]) == .research)
    }
}

@Suite("Chat work snapshot")
struct ChatWorkStateServiceTests {

    private func assistant(_ parts: MessagePartContent...) -> Message {
        Message(role: .assistant, content: "", parts: parts)
    }

    private func taskCall(_ name: String, args: String, result: String? = nil) -> MessagePartContent {
        .toolCall(name: name, args: args, result: result, callID: UUID().uuidString)
    }

    @Test("only mutating calls count as touched files")
    func touchedFilesIgnoreReads() {
        let messages = [
            assistant(taskCall("read_file", args: #"{"path":"/tmp/read.swift"}"#, result: "ok")),
            assistant(taskCall("write_file", args: #"{"path":"/tmp/written.swift"}"#, result: "ok")),
            assistant(taskCall("edit_file", args: #"{"file_path":"/tmp/edited.swift"}"#, result: "ok")),
        ]
        let snapshot = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: true, messages: messages)
        #expect(snapshot.filesTouchedThisTurn == ["/tmp/written.swift", "/tmp/edited.swift"])
    }

    @Test("a truncated argument payload is not counted")
    func truncatedArgsAreIgnored() {
        let messages = [assistant(taskCall("write_file", args: #"{"path":"/tmp/a.s"#, result: "ok"))]
        let snapshot = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: true, messages: messages)
        #expect(snapshot.filesTouchedThisTurn.isEmpty)
    }

    @Test("the current tool is the last call without a result")
    func currentTool() {
        let messages = [
            assistant(taskCall("grep", args: "{}", result: "done")),
            assistant(taskCall("run_command", args: #"{"command":"swift test"}"#)),
        ]
        let snapshot = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: true, messages: messages)
        #expect(snapshot.currentToolName == "run_command")
        #expect(snapshot.stage == .test)
    }

    @Test("only running sub-agents are listed")
    func runningSubagents() {
        let running = ChatSession(id: "a", title: "A", directory: "/tmp",
                                  parentSessionID: "p",
                                  subagentStatus: SubagentRunner.statusRunning)
        let done = ChatSession(id: "b", title: "B", directory: "/tmp",
                               parentSessionID: "p",
                               subagentStatus: SubagentRunner.statusDone)
        let snapshot = ChatWorkStateService.snapshot(
            sessionID: "p", isLoading: false, messages: [], subagents: [running, done])
        #expect(snapshot.runningSubagents.map(\.id) == ["a"])
    }

    @Test("approvals, tasks and context pass through")
    func passthrough() {
        let approval = PendingToolApproval(
            callID: "c1", tool: "write_file", message: "write", isDestructive: false)
        let task = ExpectedTask(sessionID: "s1", text: "Do it", status: .deferred)
        let snapshot = ChatWorkStateService.snapshot(
            sessionID: "s1", isLoading: true, messages: [],
            approvals: [approval], expectedTasks: [task],
            goalTitle: "Goal", goalStep: "Step",
            gitBranch: "main", gitDirtyFiles: ["a.swift"])
        #expect(snapshot.pendingApprovals.map(\.callID) == ["c1"])
        #expect(snapshot.expectedTasks.map(\.id) == [task.id])
        #expect(snapshot.goalTitle == "Goal")
        #expect(snapshot.goalStep == "Step")
        #expect(snapshot.gitBranch == "main")
        #expect(snapshot.gitDirtyFiles == ["a.swift"])
    }
}
