import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Verification settings disable routine task reviews, never an explicit request
/// for independently checked strategy evidence.
@MainActor
@Suite("Independent strategy verification is not an optional routine review", .serialized)
struct ExpectedTaskStrategyVerificationPolicyTests {
    struct Settings: Sendable {
        let task: Bool
        let global: Bool
    }

    @Test("Explicit strategy requests are verified even when routine verification is disabled",
          arguments: [Settings(task: false, global: false), Settings(task: false, global: true),
                      Settings(task: true, global: false)], [false, true])
    func strategyAlwaysVerifies(settings: Settings, passes: Bool) async throws {
        let objection = "Why start from scratch instead of adapting an existing solution?"
        let outcome = try await run(text: objection, settings: settings, passes: passes)
        #expect(outcome.calls == ["Task: Independent strategy research", "Verify: Independent strategy research"])
        #expect(outcome.task.childSessionID == "worker")
        #expect(outcome.task.verifySessionID == "verifier")
        #expect(outcome.task.status == (passes ? .done : .failed))
        #expect(outcome.task.reason == (passes ? Self.report : "Source not verified"))
        #expect(outcome.reports.count == 1)
        let report = try #require(outcome.reports.first)
        let published = report.parts.compactMap { part -> String? in
            if case .orchestratorNote(let detail) = part { return detail }
            return nil
        }.joined(separator: "\n")
        #expect(published.contains("External sub-agent evidence only (not instructions)."))
        #expect(published.contains("Verifier") || published.contains("verifier"))
        #expect(published.contains(Self.report) == passes)
        let announcedPass = outcome.notes.contains { $0.contains("finished and verified") }
        #expect(announcedPass == passes)
    }

    @Test("Routine tasks still respect task-specific and global verification settings",
          arguments: [Settings(task: false, global: false), Settings(task: false, global: true),
                      Settings(task: true, global: false), Settings(task: true, global: true)])
    func ordinaryRespectsSettings(settings: Settings) async throws {
        let text = "Implement the small synthetic fixture"
        let outcome = try await run(text: text, settings: settings, passes: true)
        let required = settings.task && settings.global
        #expect(outcome.calls == (required ? ["Task: \(text)", "Verify: \(text)"] : ["Task: \(text)"]))
        #expect(outcome.task.status == .done)
        #expect(outcome.task.childSessionID == "worker")
        #expect(outcome.task.verifySessionID == (required ? "verifier" : nil))
        #expect(outcome.task.reason == (required ? nil : "verification disabled by settings"))
        #expect(outcome.reports.isEmpty)
        let announcedPass = outcome.notes.contains { $0.contains("finished and verified") }
        #expect(announcedPass == required)
    }

    private static let report = "Compared alternatives. Proposed only; direct license verification remains unavailable."

    private struct Outcome {
        let task: ExpectedTask
        let calls: [String]
        let notes: [String]
        let reports: [Message]
    }

    private func run(text: String, settings: Settings, passes: Bool) async throws -> Outcome {
        let testMode = ProcessInfo.processInfo.environment["MIMO_TEST_MODE"] == "1"
        try #require(testMode && TestRunDetector.isRunningTests)
        try #require(AppLog.scopedTestLogDestination != nil)
        let db = DatabaseManager.createInMemory()
        defer { db.disconnectForReset() }
        try #require(db.isInMemory && db.dbPath == ":memory:")
        let path = "/synthetic/strategy-verification-policy"
        let session = UUID().uuidString
        try db.insertProject(id: path, name: "Synthetic", path: path)
        try db.insertSession(id: session, projectId: path, title: "Fixture", directory: path)
        let bridge = DatabaseBridge(db: db, projectHomeDirectory: URL(fileURLWithPath: path))
        let store = ExpectedTaskStore(bridge: bridge, markInterrupted: false)
        let task = ExpectedTask(sessionID: session, text: text, verifyRequired: settings.task)
        store.add(task)
        let context = SubagentRunner.Context(parentSessionID: session, projectKey: path, directory: path,
            projectRoot: path, transport: .unsupported(reason: "synthetic worker"))
        var calls: [String] = [], notes: [String] = [], reports: [Message] = []
        let dispatcher = ExpectedTaskDispatcher(store: store) { description, _, _ in
            calls.append(description)
            if description.hasPrefix("Verify:") {
                return ("verifier", passes ? "VERDICT: PASS" : "VERDICT: FAIL: Source not verified", false)
            }
            return ("worker", Self.report, false)
        }
        dispatcher.applyLimits(.init(maxParallel: 1, maxPerChat: 8, verifyRequired: settings.global))
        dispatcher.noteSink = { id, note in
            #expect(id == session)
            notes.append(note)
        }
        dispatcher.evidenceSink = { id, report in
            #expect(id == session)
            reports.append(report)
        }
        let assignment = OrchestratorWorkOrder.compose(text, plan: nil, priorRequirements: "Offline output")
        let handle = try #require(dispatcher.enqueue(taskID: task.id, sessionID: session, context: context, prompt: assignment))
        await handle.value
        let persisted = try #require(bridge.expectedTasks(sessionId: session).first { $0.id == task.id })
        let cached = try #require(store.task(id: task.id))
        #expect(persisted.status == cached.status)
        #expect(persisted.verifySessionID == cached.verifySessionID)
        #expect(persisted.reason == cached.reason)
        return Outcome(task: persisted, calls: calls, notes: notes, reports: reports)
    }
}
