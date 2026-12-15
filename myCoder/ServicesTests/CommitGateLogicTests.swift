import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Commit gate")
struct CommitGateLogicTests {

    private func task(_ status: ExpectedTask.Status, text: String = "Change a.swift") -> ExpectedTask {
        ExpectedTask(sessionID: "s1", text: text, status: status)
    }

    @Test("nothing in flight means no block")
    func noTasks() {
        #expect(CommitGateLogic.blockingTasks([]).isEmpty)
        #expect(CommitGateLogic.blockingTasks([
            task(.done), task(.failed), task(.cancelled),
        ]).isEmpty)
    }

    @Test("in-flight statuses block")
    func inFlightBlocks() {
        for status in [ExpectedTask.Status.assessing, .runningParallel, .verifying, .deferred] {
            #expect(CommitGateLogic.blockingTasks([task(status)]).count == 1,
                    "\(status) must block")
        }
    }

    @Test("pending, queued and interrupted directives block too (F-WT-7)")
    func pendingStatesBlock() {
        for status in [ExpectedTask.Status.pending, .queuedInline, .interrupted] {
            #expect(CommitGateLogic.blockingTasks([task(status)]).count == 1,
                    "\(status) must block")
        }
    }

    @Test("the message names the blocking tasks")
    func messageNamesTasks() {
        let message = CommitGateLogic.blockedMessage([
            task(.runningParallel, text: "Refactor parser"),
        ])
        #expect(message.contains("Refactor parser"))
        #expect(message.contains("blocked"))
    }

    @Test("many tasks are summarised, not dumped")
    func messageSummarises() {
        let tasks = (0..<8).map { task(.runningParallel, text: "t\($0)") }
        let message = CommitGateLogic.blockedMessage(tasks)
        #expect(message.contains("and 3 more"))
    }
}
