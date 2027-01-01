import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderServicesExecution

@Suite("Execution contracts at the module boundary")
struct ExecutionContractsTests {
    @Test func acceptsStructuredTasksAndRejectsBlankOrUnanchoredInstructions() throws {
        let task = try AtomicTaskParser.parse(#"""
        {"atomicTask":"  Add field ", "tdd":{"steps":[1,"  "," red ","green"]},
        "tddSteps":["ignored"],"acceptance":["OK"],"knownGaps":[" pending "],
        "refs":[{"path":" "},{"path":" src/main.swift ","symbol":" main ","why":" entry ",
        "startLine":" 4 ","endLine":8},{"path":"test.swift","symbol":" "}]}
        """#)
        #expect(!task.isEmpty)
        #expect(task.atomicTask == "Add field")
        #expect(task.tddSteps == ["red","green"])
        #expect(task.acceptance == ["OK"])
        #expect(task.knownGaps == ["pending"])
        #expect(task.refs == [TaskReference(path: "src/main.swift", symbol: "main", startLine: 4, endLine: 8, why: "entry"),
                              TaskReference(path: "test.swift")])
        let flat = try AtomicTaskParser.parse(#"{"atomicTask":"X","tddSteps":["fallback"]}"#)
        #expect(flat.tddSteps == ["fallback"])
        for invalid in ["", "no location", "{}", #"{"atomicTask":" "}"#] {
            #expect(throws: (any Error).self) { try AtomicTaskParser.parse(invalid) }
        }
    }

    @Test func freeFormKeepsFirstRangePerStartAndPath() throws {
        let task = try AtomicTaskParser.parse("🔍 a/main.js:4–8 a/main.js:4-10 b/main.js:4 a/main.js:11")
        #expect(task.refs == [TaskReference(path: "a/main.js", startLine: 4, endLine: 8),
                              TaskReference(path: "b/main.js", startLine: 4),
                              TaskReference(path: "a/main.js", startLine: 11)])
    }

    @Test func explicitBackgroundOnlyForParallelShell() {
        for name in ["list_dir", "read_file", "grep", "glob"] {
            #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: name, arguments: [:])))
        }
        for name in ["custom", "edit_file", "run_command"] {
            #expect(!ParallelToolBatchLogic.isEligible(WebToolCall(name: name, arguments: [:])))
        }
        #expect(ParallelToolBatchLogic.isEligible(WebToolCall(name: "run_command", arguments: ["background":"true"])))
    }

    @Test func shellAndTerminalState() throws {
        typealias Logic = BackgroundCommandLogic
        #expect(!Logic.isLongLived(command: " "))
        #expect(Logic.isBackgroundWorthy(command: "npm run dev"))
        #expect(!Logic.isBackgroundWorthy(command: "npm run build"))
        #expect(Logic.isShellBackgrounded(command: "tool & \ndone"))
        #expect(!Logic.isShellBackgrounded(command: "tool &&\nother"))
        let now = Date()
        var finished = BackgroundCommandTask(id: "old", command: "done", workingDirectory: "/")
        finished.state = .completed
        finished.exitCode = 0
        #expect(Logic.runningTerminalsSection(tasks: [finished]) == nil)
        #expect(!Logic.needsCompletionReport(finished, reported: []))
        finished.outputSettled = true
        #expect(Logic.needsCompletionReport(finished, reported: []))
        #expect(!Logic.needsCompletionReport(finished, reported: ["old"]))
        finished.deliveredInline = true
        #expect(!Logic.needsCompletionReport(finished, reported: []))
        let tasks = (0...10).map { index in
            BackgroundCommandTask(id: "id-\(index)", command: "first\n" + String(repeating: "x", count: 120),
                                  workingDirectory: "/", createdAt: now.addingTimeInterval(-Double(index * 60)))
        }
        let lines = try #require(Logic.runningTerminalsSection(tasks: [finished] + tasks.reversed(), now: now))
            .split(separator: "\n")
        #expect(lines.count == 10)
        #expect(lines.first?.contains("id-0") == true)
        #expect(lines.first?.contains("…") == true)
        #expect(lines.last?.contains("id-9") == true)
    }

    @Test func githubEffectsRespectFlagsAndSubcommands() {
        for command in ["-R org/name repo delete","--hostname host repo archive","repo edit --visibility=private",
                        "repo sync --force","pr merge","secret set","workflow disable","auth logout",
                        "api --method DELETE endpoint", "api --method=PATCH endpoint", "api -XPUT endpoint"] {
            #expect(DestructiveCommandGuard.ghReason(command.components(separatedBy: " ")) != nil, "\(command)")
        }
        for command in ["--help","repo view","api --method GET endpoint","issue list"] {
            #expect(DestructiveCommandGuard.ghReason(command.components(separatedBy: " ")) == nil, "\(command)")
        }
    }

    private actor Gauge {
        var active = 0
        var peak = 0
        func probe() async {
            active += 1
            peak = max(active, peak)
            await Task.yield()
            active -= 1
        }
    }

    @Test func minimumPermitSerializesContendingJobs() async {
        let gate = AsyncSemaphore(limit: 0)
        let gauge = Gauge()
        await gate.acquire()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<50 {
                group.addTask {
                    await gate.acquire()
                    await gauge.probe()
                    await gate.release()
                }
            }
            await Task.yield()
            await gate.release()
        }
        #expect(await gauge.peak == 1)
    }
}
