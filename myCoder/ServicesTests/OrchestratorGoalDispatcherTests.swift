import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Goal waves")
struct GoalWaveLogicTests {

    private func item(_ title: String, _ status: UserGoal.PlanItem.Status) -> UserGoal.PlanItem {
        UserGoal.PlanItem(title: title, status: status)
    }

    @Test("only todo and in-progress steps are eligible")
    func eligibility() {
        let plan = [
            item("done", .done),
            item("todo", .todo),
            item("running", .inProgress),
            item("blocked", .blocked),
        ]
        let waves = GoalWaveLogic.waves(for: plan)
        #expect(waves.count == 1)
        #expect(waves[0].items.map(\.item.title) == ["todo", "running"])
        #expect(waves[0].items.map(\.planIndex) == [1, 2])
    }

    @Test("an empty or fully-done plan has no waves")
    func noWaves() {
        #expect(GoalWaveLogic.waves(for: []).isEmpty)
        #expect(GoalWaveLogic.waves(for: [item("a", .done)]).isEmpty)
    }

    @Test("waves respect the size limit and keep the plan order")
    func chunking() {
        let plan = (0..<7).map { item("s\($0)", .todo) }
        let waves = GoalWaveLogic.waves(for: plan, maxItemsPerWave: 3)
        #expect(waves.map { $0.items.count } == [3, 3, 1])
        #expect(waves.map(\.index) == [0, 1, 2])
        #expect(waves.flatMap { $0.items }.map(\.planIndex) == Array(0..<7))
    }

    @Test("a zero or negative limit still makes progress")
    func degenerateLimit() {
        let waves = GoalWaveLogic.waves(for: [item("a", .todo), item("b", .todo)],
                                        maxItemsPerWave: 0)
        #expect(waves.map { $0.items.count } == [1, 1])
    }

    @Test("finished means a non-empty plan with every step done")
    func finished() {
        #expect(!GoalWaveLogic.isFinished([]))
        #expect(!GoalWaveLogic.isFinished([item("a", .todo)]))
        #expect(GoalWaveLogic.isFinished([item("a", .done), item("b", .done)]))
    }
}

@MainActor
@Suite("Orchestrator goal dispatcher", .serialized)
struct OrchestratorGoalDispatcherTests {

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("goal-dispatch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func makeGoal(plan: [UserGoal.PlanItem], in home: URL) throws -> UserGoal {
        let goal = UserGoal(title: "Goal", plan: plan, state: .active)
        try GoalStore.save([goal], homeDirectory: home)
        return goal
    }

    private func load(_ id: UUID, in home: URL) -> UserGoal? {
        GoalStore.load(homeDirectory: home).first { $0.id == id }
    }

    private final class SeenBox {
        var items: [String] = []
    }

    @Test("a verified wave marks every step done")
    func verifiedWave() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [
            UserGoal.PlanItem(title: "a", status: .todo),
            UserGoal.PlanItem(title: "b", status: .todo),
        ], in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        let seen = SeenBox()
        dispatcher.runStep = { _, item in
            seen.items.append(item.title)
            return .init(verified: true, summary: "checked \(item.title)")
        }

        let waves = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
        #expect(waves == 1)
        #expect(seen.items == ["a", "b"])
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.allSatisfy { $0.status == .done })
        #expect(stored.plan[0].note == "checked a")
    }

    @Test("wave outcome lands by title when the plan shifts mid-wave (F-GO-3)")
    func waveOutcomeFollowsTitleNotIndex() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [
            UserGoal.PlanItem(title: "a", status: .todo),
            UserGoal.PlanItem(title: "b", status: .todo),
        ], in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, item in
            if item.title == "a" {
                // Конкурентный todo-sync вставил шаг перед a во время хода.
                _ = try? GoalStore.mutate(id: goal.id, homeDirectory: home) { stored in
                    stored.plan.insert(UserGoal.PlanItem(title: "x", status: .todo), at: 0)
                }
            }
            return .init(verified: true, summary: "ok \(item.title)")
        }

        _ = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home, maxWavesPerCycle: 1)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.map(\.title) == ["x", "a", "b"])
        #expect(stored.plan[0].status == .todo)
        #expect(stored.plan[1].status == .done)
        #expect(stored.plan[2].status == .done)
    }

    @Test("a step blocked by the user mid-wave is not stomped (F-GO-3)")
    func blockedMidWavePreserved() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [
            UserGoal.PlanItem(title: "a", status: .todo),
            UserGoal.PlanItem(title: "b", status: .todo),
        ], in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, item in
            if item.title == "a" {
                _ = try? GoalStore.mutate(id: goal.id, homeDirectory: home) { stored in
                    if let b = stored.plan.firstIndex(where: { $0.title == "b" }) {
                        stored.plan[b].status = .blocked
                    }
                }
            }
            return .init(verified: item.title == "a", summary: "s")
        }

        _ = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home, maxWavesPerCycle: 1)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan[0].status == .done)
        #expect(stored.plan[1].status == .blocked)
        #expect(stored.plan[1].note == nil)
    }

    @Test("a failed step stays todo with its note and stops the cycle")
    func failedWaveStops() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [UserGoal.PlanItem(title: "a", status: .todo)], in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, _ in .init(verified: false, summary: "could not verify") }

        let waves = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
        #expect(waves == 1)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan[0].status == .todo)
        #expect(stored.plan[0].note == "could not verify")
    }

    @Test("without a step runner nothing runs")
    func noRunner() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [UserGoal.PlanItem(title: "a", status: .todo)], in: home)
        let waves = await OrchestratorGoalDispatcher().runNextWave(goalID: goal.id, homeDirectory: home)
        #expect(waves == 0)
    }

    @Test("the wave count is bounded")
    func bounded() async throws {
        let home = try makeHome()
        let plan = (0..<6).map { UserGoal.PlanItem(title: "s\($0)", status: .todo) }
        let goal = try makeGoal(plan: plan, in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, _ in .init(verified: true, summary: "ok") }

        let waves = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home,
                                                 maxWavesPerCycle: 1)
        #expect(waves == 1)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.filter { $0.status == .done }.count == 5)
    }

    @Test("the step count is bounded")
    func boundedSteps() async throws {
        let home = try makeHome()
        let plan = (0..<6).map { UserGoal.PlanItem(title: "s\($0)", status: .todo) }
        let goal = try makeGoal(plan: plan, in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, _ in .init(verified: true, summary: "ok") }

        let waves = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home,
                                                 maxStepsPerCycle: 2)
        #expect(waves == 1)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.filter { $0.status == .done }.count == 2)
    }

    @Test("cancel stops the cycle after the current step")
    func cancelStops() async throws {
        let home = try makeHome()
        let plan = (0..<4).map { UserGoal.PlanItem(title: "s\($0)", status: .todo) }
        let goal = try makeGoal(plan: plan, in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        let seen = SeenBox()
        dispatcher.runStep = { _, item in
            seen.items.append(item.title)
            if seen.items.count == 1 { dispatcher.cancel() }
            return .init(verified: true, summary: "ok")
        }

        _ = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
        #expect(seen.items == ["s0"])
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.filter { $0.status == .done }.count == 1)
    }

    @Test("a duplicate title updates its own index only")
    func duplicateTitles() async throws {
        let home = try makeHome()
        let goal = try makeGoal(plan: [
            UserGoal.PlanItem(title: "same", status: .todo),
            UserGoal.PlanItem(title: "same", status: .todo),
        ], in: home)
        let dispatcher = OrchestratorGoalDispatcher()
        dispatcher.runStep = { _, _ in .init(verified: true, summary: "ok") }

        _ = await dispatcher.runNextWave(goalID: goal.id, homeDirectory: home)
        let stored = try #require(load(goal.id, in: home))
        #expect(stored.plan.allSatisfy { $0.status == .done })
    }
}
