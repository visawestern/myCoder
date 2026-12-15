import Foundation
import Testing
@testable import myCoder
@testable import MyCoderUI
@testable import MyCoderServices
@testable import MyCoderCore
@testable import MyCoderStorage

/// Регрессии аудита CEO-режима (C5, R6–R11): дубли ID, одно сообщение на
/// итерацию, устаревший ответ, ошибки/рестарт, повторный вход, выбор проекта
/// и stop() посреди итерации. Всё через порты — без модели, БД и UI.
@MainActor
@Suite("CEO controller — robustness regressions")
struct CEOControllerRobustnessTests {

    let spec = """
    ## MOD-01: Tokenizer
    source: docs/ref.md
    - REQ: deterministic
    - AC: Same input yields identical token IDs
    test: TEST_MOD-01
    """

    let pass = "TEST_MOD-01: PASS\nPASS: Same input yields identical token IDs\nReference: ref.md\ndeviation: none"

    /// Изолированный контроллер: ничего не читает и не пишет на диск.
    private func makeController(persisted: CEOTestBox<[CEOModeSnapshot]> = CEOTestBox([]),
                                restore: CEOModeSnapshot? = nil) -> CEOModeController {
        var ports = CEOModeController.Ports()
        ports.generateSpec = { _ in self.spec }
        ports.selectProject = { _ in false }
        ports.openChat = { title in "chat-\(title)" }
        ports.applyGoal = { _ in }
        ports.persist = { persisted.value.append($0) }
        ports.restore = { restore }
        return CEOModeController(ports: ports)
    }

    // MARK: C5 — duplicate module IDs

    @Test func duplicateModuleHeadingsBlockWithDuplicateIDInsteadOfCrashing() async throws {
        let c = makeController()
        c.ports.generateSpec = { _ in
            "## MOD-1: A\n- AC: a\ntest: T1\n## MOD-1: B\n- AC: b\ntest: T2"
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        #expect(c.snapshot.phase == .blocked)
        #expect(c.snapshot.issues.contains { $0.code == "DUPLICATE_ID" })
        #expect(c.snapshot.statuses == ["MOD-1": .pending])
        try await c.acceptSpec()
        #expect(c.snapshot.chats.isEmpty)
    }

    @Test func wavesAndGoalsTolerateDuplicateIDs() {
        let plan = CEOPlan(spec: "", modules: [
            CEOModule(id: "MOD-1", title: "A"),
            CEOModule(id: "MOD-1", title: "B"),
            CEOModule(id: "MOD-2", title: "C", childIDs: ["MOD-1"])
        ])
        #expect(CEOWavePlanner.waves(for: plan) == [["MOD-1"], ["MOD-2"]])
        #expect(CEOGoalDeriver.goals(for: plan).map(\.id) == ["GOAL-MOD-1", "GOAL-MOD-2", "INTEGRATION"])
        #expect(plan.uniqueModules.map(\.title) == ["A", "C"])
    }

    // MARK: R6/R7 — one message per iteration, fresh answer only

    @Test func eachIterationSendsExactlyOneMessageWithCritiqueAndPrompt() async throws {
        let c = makeController()
        var sent: [String] = []
        var answers = ["TODO: later", pass]
        c.ports.sendTask = { _, text in
            sent.append(text)
            return answers.removeFirst()
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        let prompt = CEOModeController.modulePrompt(c.snapshot.plan.modules[0])
        #expect(c.snapshot.phase == .done)
        #expect(sent.count == 2)
        #expect(sent[0] == prompt)
        #expect(sent[1].hasPrefix("Critique (no solution hints):\n"))
        #expect(sent[1].contains("Placeholder text"))
        #expect(sent[1].hasSuffix("\n\n" + prompt))
        #expect(c.snapshot.attempts["MOD-01"] == 1)
    }

    @Test func staleAssistantMessageIsNotAcceptedAsAnswer() {
        let old = Message(id: "a1", role: .assistant, content: "old answer", isFinished: true)
        let user = Message(id: "u2", role: .user, content: "new task")
        let baseline = CEOModeController.AnswerBaseline(ids: ["a1"], count: 1)
        #expect(CEOModeController.freshAssistantAnswer(in: [old], after: baseline) == nil)
        #expect(CEOModeController.freshAssistantAnswer(in: [old, user], after: baseline) == nil)
        let streaming = Message(id: "a3", role: .assistant, content: "partial", isFinished: false)
        #expect(CEOModeController.freshAssistantAnswer(in: [old, user, streaming], after: baseline) == nil)
        let fresh = Message(id: "a3", role: .assistant, content: "new answer", isFinished: true)
        #expect(CEOModeController.freshAssistantAnswer(in: [old, user, fresh], after: baseline) == "new answer")
    }

    @Test func awaitFreshAnswerSnapshotsBaselineBeforePostingAndWaits() async throws {
        let old = Message(id: "a1", role: .assistant, content: "old answer", isFinished: true)
        var store = [old]
        var events: [String] = []
        var polls = 0
        let answer = try await CEOModeController.awaitFreshAnswer(
            post: { events.append("post") },
            load: {
                events.append("load")
                polls += 1
                if polls == 3 {
                    store.append(Message(id: "u2", role: .user, content: "task"))
                    store.append(Message(id: "a3", role: .assistant, content: "new", isFinished: true))
                }
                return store
            },
            // Щедрый лимит: под нагрузкой полного прогона главный актор
            // бывает занят минутами (в обоих полных прогонах 60с не хватило);
            // проверяется порядок и свежесть ответа, а не скорость.
            timeout: 240, pollNanoseconds: 1_000_000)
        #expect(answer == "new")
        #expect(Array(events.prefix(2)) == ["load", "post"])

        await #expect(throws: (any Error).self) {
            _ = try await CEOModeController.awaitFreshAnswer(
                post: {}, load: { [old] }, timeout: 0.05, pollNanoseconds: 5_000_000)
        }
    }

    // MARK: R8 — errors and restart never leave `.running` forever

    @Test func sendErrorPausesModuleSurfacesErrorAndResumeContinues() async throws {
        let persisted = CEOTestBox<[CEOModeSnapshot]>([])
        let c = makeController(persisted: persisted)
        var fail = true
        c.ports.sendTask = { _, _ in
            if fail { throw AppActionError.failed("CEO chat did not answer in time") }
            return self.pass
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        await #expect(throws: (any Error).self) { try await c.acceptSpec() }
        #expect(c.snapshot.phase == .paused)
        #expect(c.snapshot.statuses["MOD-01"] == .pending)
        #expect(c.snapshot.lastError?.contains("did not answer in time") == true)
        #expect(persisted.value.last?.phase == .paused)
        #expect(!c.isRunning)

        fail = false
        try await c.resume()
        #expect(c.snapshot.phase == .done)
        #expect(c.snapshot.lastError == nil)
    }

    @Test func restoredRunningSnapshotBecomesPausedAndResumable() async throws {
        var saved = CEOModeSnapshot()
        saved.plan = CEOSpecDecomposer.decompose(spec)
        saved.statuses = ["MOD-01": .inProgress]
        saved.chats = ["MOD-01": "chat"]
        saved.currentModuleID = "MOD-01"
        saved.phase = .running
        let c = makeController(restore: saved)
        #expect(c.snapshot.phase == .paused)
        #expect(c.snapshot.statuses["MOD-01"] == .pending)
        c.ports.sendTask = { _, _ in self.pass }
        try await c.resume()
        #expect(c.snapshot.phase == .done)
    }

    @Test func snapshotSavedBeforeLastErrorFieldStillDecodes() throws {
        let legacy = """
        {"task":"t","projectPath":"/p","specText":"s","plan":{"spec":"s","modules":[]},
         "issues":[],"statuses":{},"evidence":{},"critiques":{},"chats":{},"attempts":{},
         "phase":"paused"}
        """
        let decoded = try JSONDecoder().decode(CEOModeSnapshot.self, from: Data(legacy.utf8))
        #expect(decoded.phase == .paused)
        #expect(decoded.lastError == nil)
    }

    // MARK: R9 — single drain at a time

    @Test func secondAcceptOrResumeWhileDrainingDoesNotStartSecondDrain() async throws {
        let c = makeController()
        let gate = CEOTestGate()
        var sends = 0
        c.ports.sendTask = { _, _ in
            sends += 1
            await gate.wait()
            return self.pass
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        let first = Task { try await c.acceptSpec() }
        await ceoWaitUntil { sends == 1 }
        #expect(c.isRunning)
        try await c.acceptSpec()
        c.pause()
        try await c.resume()  // paused while the first iteration is in flight
        #expect(sends == 1)
        gate.open()
        try await first.value
        #expect(sends == 1)
    }

    // MARK: R10 — chats open in the task's project

    @Test func projectIsSelectedBeforeChatsAreOpened() async throws {
        let c = makeController()
        var events: [String] = []
        c.ports.selectProject = { path in events.append("select \(path)"); return true }
        c.ports.openChat = { title in events.append("open \(title)"); return "chat" }
        c.ports.sendTask = { _, _ in self.pass }
        try await c.submitTask("task", projectPath: "/tmp/project-x")
        try await c.acceptSpec()
        #expect(events.first == "select /tmp/project-x")
        #expect(events.dropFirst().allSatisfy { $0.hasPrefix("open ") })
        #expect(events.count == 2)
    }

    @Test func workspaceMatchingUsesNormalizedProjectPath() {
        let a = Workspace(id: "a", name: "A", path: "/tmp/ceo-a")
        let b = Workspace(id: "b", name: "B", path: "/tmp/ceo-b/")
        #expect(CEOModeController.workspace(matching: "/tmp/ceo-b", in: [a, b])?.id == "b")
        #expect(CEOModeController.workspace(matching: "/tmp/none", in: [a, b]) == nil)
        #expect(CEOModeController.workspace(matching: "", in: [a, b]) == nil)
    }

    // MARK: R11 — stop() mid-flight

    @Test func stopDuringIterationDoesNotLeakIntoFreshSnapshot() async throws {
        let persisted = CEOTestBox<[CEOModeSnapshot]>([])
        let c = makeController(persisted: persisted)
        c.ports.sendTask = { _, _ in
            c.stop()
            return self.pass
        }
        try await c.submitTask("task", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.phase == .idle)
        #expect(c.snapshot.statuses.isEmpty)
        #expect(c.snapshot.evidence.isEmpty)
        #expect(persisted.value.last?.phase == .idle)
        #expect(!c.isRunning)
    }

    @Test func stopAndNewTaskMidFlightKeepsNewTaskClean() async throws {
        let c = makeController()
        var calls = 0
        c.ports.sendTask = { _, _ in
            calls += 1
            if calls == 1 {
                c.stop()
                try await c.submitTask("second", projectPath: "/tmp/q")
            }
            return "FAIL"
        }
        try await c.submitTask("first", projectPath: "/tmp/p")
        try await c.acceptSpec()
        #expect(c.snapshot.task == "second")
        #expect(c.snapshot.phase == .awaitingApproval)
        #expect(c.snapshot.statuses == ["MOD-01": .pending])
        #expect(c.snapshot.critiques.isEmpty)
        #expect(c.snapshot.attempts.isEmpty)
        #expect(calls == 1)
    }
}

/// Изменяемая ссылка для захвата в портах.
final class CEOTestBox<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

/// Ручной затвор: держит sendTask «в полёте», пока тест не откроет его.
@MainActor
final class CEOTestGate {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { continuations.append($0) }
    }

    func open() {
        isOpen = true
        continuations.forEach { $0.resume() }
        continuations = []
    }
}

/// Ждёт условие, отдавая управление main actor (без фиксированных sleep).
@MainActor
func ceoWaitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
}
