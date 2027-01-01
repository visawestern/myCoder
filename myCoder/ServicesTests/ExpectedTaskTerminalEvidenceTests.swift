import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Expected task terminal evidence belongs to the same committed image")
struct ExpectedTaskTerminalEvidenceTests {
    @Test("An earlier note callback cannot lend a replaced terminal image to older report evidence",
          arguments: [false, true], [false, true])
    func exactTerminalAfterNote(passes: Bool, replaceTerminal: Bool) async throws {
        try #require(ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1" && TestRunDetector.isRunningTests)
        try #require(AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let directory = "/synthetic/terminal-evidence", session = "terminal-evidence"
        try db.insertProject(id: directory, name: "Synthetic", path: directory)
        try db.insertSession(id: session, projectId: directory, title: "Synthetic", directory: directory)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: directory))
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let objection = "Почему ты начал с нуля вместо готового проекта?"
        let task = ExpectedTask(sessionID: session, text: objection)
        store.add(task)
        let context = SubagentRunner.Context(parentSessionID: session, projectKey: directory, directory: directory,
            projectRoot: directory, transport: .unsupported(reason: "synthetic fake"))
        var evidence: [Message] = []
        var terminalNoteObserved = false
        let dispatcher = ExpectedTaskDispatcher(store: store, maxConcurrent: 1) { description, _, _ in
            description.hasPrefix("Verify")
                ? ("verifier", passes ? "VERDICT: PASS" : "VERDICT: FAIL: incomplete comparison", false)
                : ("worker", "Independent report", false)
        }
        dispatcher.evidenceSink = { _, message in evidence.append(message) }
        dispatcher.noteSink = { _, text in
            guard text.contains("finished and verified") || text.contains("failed verification") else { return }
            terminalNoteObserved = true
            guard replaceTerminal, var changed = store.task(id: task.id) else { return }
            changed.reason = "Changed terminal image during note callback"
            do {
                try db.updateExpectedTask(changed)
                store.load(sessionID: session)
            } catch {
                Issue.record("Synthetic replacement failed: \(error)")
            }
        }
        let order = OrchestratorWorkOrder.compose(objection, plan: nil, priorRequirements: "Offline index.html")
        let handle = try #require(dispatcher.enqueue(taskID: task.id, sessionID: session, context: context, prompt: order))
        await handle.value
        #expect(terminalNoteObserved)
        #expect(store.task(id: task.id)?.status == (passes ? .done : .failed))
        if replaceTerminal {
            #expect(store.task(id: task.id)?.reason == "Changed terminal image during note callback")
            #expect(evidence.isEmpty)
        } else {
            #expect(evidence.count == 1)
        }
    }
}
