import Foundation
import Testing
@testable import myCoder

/// Оркестратор CEO с подменёнными портами: никакой сети, модели, БД и UI.
/// Продовые реализации живут в самих портах и включаются только nil.
@MainActor
@Suite("CEO controller — autonomous loop")
struct CEOModeControllerTests {

    let spec = """
    ## MOD-01: Tokenizer
    source: docs/ref.md
    - REQ: deterministic
    - AC: Same input yields identical token IDs
    test: TEST_MOD-01
    """

    private func controller(answers: [String],
                            onCritique: @escaping (String) -> Void = { _ in }) -> CEOModeController {
        let c = CEOModeController()
        var queue = answers
        c.ports.generateSpec = { _ in self.spec }
        c.ports.openChat = { title in "chat-\(title)" }
        c.ports.sendTask = { _, _ in queue.isEmpty ? "" : queue.removeFirst() }
        c.ports.notifyCritique = { _, text in onCritique(text) }
        c.ports.applyGoal = { _ in }
        return c
    }

    @Test func submitTaskProducesSpecAwaitingCustomerApproval() async throws {
        let c = controller(answers: [])
        try await c.submitTask("Build a tokenizer", projectPath: "/tmp/project")
        #expect(c.snapshot.phase == .awaitingApproval)
        #expect(c.snapshot.plan.modules.count == 1)
        #expect(c.snapshot.issues.isEmpty)
    }

    @Test func invalidPlanIsBlockedWithoutInventingWork() async throws {
        let c = controller(answers: [])
        c.ports.generateSpec = { _ in "## MOD-01: Broken\nchildren: MISSING\n- REQ: x\ntest: T" }
        try await c.submitTask("task", projectPath: "/tmp/p")
        #expect(c.snapshot.phase == .blocked)
        #expect(c.snapshot.issues.contains { $0.code == "BROKEN_CHILD" })
        #expect(c.snapshot.chats.isEmpty)
    }

    @Test func acceptSpecOpensChatAndDrivesModuleToDone() async throws {
        let c = controller(answers: [
            "TEST_MOD-01: PASS\nPASS: Same input yields identical token IDs\nReference: ref.md\ndeviation: none"
        ])
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.phase == .done)
        #expect(c.snapshot.chats["MOD-01"]?.hasPrefix("chat-") == true)
        #expect(c.snapshot.statuses["MOD-01"] == .accepted)
        #expect(c.snapshot.critiques["MOD-01"]?.isEmpty == true)
    }

    @Test func critiqueIsSentBackAndSecondAttemptCanPass() async throws {
        var critiques: [String] = []
        let c = controller(answers: [
            "TODO: later",
            "TEST_MOD-01: PASS\nPASS: Same input yields identical token IDs\nReference: ref.md\ndeviation: none"
        ], onCritique: { critiques.append($0) })
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.phase == .done)
        #expect(critiques.count == 1)
        #expect(c.snapshot.attempts["MOD-01"] == 1)
    }

    @Test func threeFailuresBlockAndDemandManualResearch() async throws {
        let c = controller(answers: ["FAIL", "FAIL", "FAIL", "FAIL"])
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.phase == .blocked)
        #expect(c.snapshot.statuses["MOD-01"] == .blocked)
        #expect(c.snapshot.critiques["MOD-01"]?.contains { $0.contains("manuals") } == true)
    }

    @Test func customerFeedbackIsRecordedAndSentToModuleChat() async throws {
        var delivered: [String] = []
        let c = CEOModeController()
        c.ports.generateSpec = { _ in self.spec }
        c.ports.openChat = { _ in "chat" }
        c.ports.sendTask = { _, text in
            delivered.append(text)
            return "TEST_MOD-01: PASS\nPASS: Same input yields identical token IDs"
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        try await c.provideFeedback("The UI must match the approved reference exactly")
        #expect(delivered.last == "The UI must match the approved reference exactly")
        #expect(c.snapshot.critiques["MOD-01"]?.contains { $0.contains("customer") } == true)
    }

    @Test func pauseStopAndRestore() async throws {
        let c = CEOModeController()
        var answers = ["FAIL",
                       "TEST_MOD-01: PASS\nPASS: Same input yields identical token IDs\nReference: docs/ref.md\ndeviation: none"]
        c.ports.generateSpec = { _ in self.spec }
        c.ports.openChat = { _ in "chat" }
        c.ports.sendTask = { _, _ in answers.removeFirst() }
        c.ports.notifyCritique = { _, _ in c.pause() }
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.phase == .paused)
        try await c.resume()
        #expect(c.snapshot.phase == .done)
        c.stop()
        #expect(c.snapshot.phase == .idle)
    }
}
