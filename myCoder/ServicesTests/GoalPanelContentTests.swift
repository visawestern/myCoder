import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@Suite("Goal panel content")
struct GoalPanelContentTests {
    @Test("Changing chats suppresses the previous goal immediately, even before reload")
    func switchChatsWithActualStore() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("goal-panel-\(UUID().uuidString)", isDirectory: true)
        defer {
            // Scratch directory only. A test assertion should not mask fixture cleanup.
            try? FileManager.default.removeItem(at: home)
        }
        let project = "/fixture"
        let a = GoalContext(chatID: "A", projectPath: project)
        let b = GoalContext(chatID: "B", projectPath: project)
        let c = GoalContext(chatID: "C", projectPath: project)
        let goalA = UserGoal(title: "Goal A", state: .active, projectPath: project, chatID: "A")
        let goalB = UserGoal(title: "Goal B", state: .paused, projectPath: project, chatID: "B")
        let doneC = UserGoal(title: "Finished C", state: .done, projectPath: project, chatID: "C")
        let projectGoal = UserGoal(title: "Project goal", state: .active, projectPath: project)
        try GoalStore.save([goalA, goalB, doneC, projectGoal], homeDirectory: home)

        func load(_ context: GoalContext) -> GoalPanelSnapshot {
            GoalPanelSnapshot(context: context, goals: GoalStore.load(homeDirectory: home)) { $0.plan }
        }

        let previous = load(a)
        #expect(previous.goal(in: a)?.id == goalA.id)
        #expect(previous.goal(in: b) == nil)
        #expect(previous.goal(in: c) == nil)
        #expect(previous.goal(in: GoalContext(chatID: "A", projectPath: "/other")) == nil)

        let current = load(b)
        #expect(current.goal(in: b)?.id == goalB.id)
        #expect(current.goal(in: a) == nil)
        // A done goal and an unrelated project goal cannot fill an empty row.
        #expect(load(c).goal(in: c) == nil)
        let projectContext = GoalContext(projectPath: project)
        #expect(load(projectContext).goal(in: projectContext)?.id == projectGoal.id)
    }

    @Test("Visible active goal beats a newer paused goal; only its plan is healed")
    func activeGoalAndPlan() {
        let context = GoalContext(chatID: "same")
        let newer = UserGoal(title: "Newer pending", state: .pending, chatID: "same")
        let active = UserGoal(title: "Active", state: .active, chatID: "same")
        let other = UserGoal(title: "Unrelated", state: .active, chatID: "other")
        let plan = [UserGoal.PlanItem(title: "Recovered step", status: .inProgress)]
        var healedIDs: [UUID] = []
        let snapshot = GoalPanelSnapshot(context: context, goals: [other, newer, active]) { goal in
            healedIDs.append(goal.id)
            return plan
        }
        #expect(snapshot.goal(in: context)?.id == active.id)
        #expect(snapshot.goal(in: context)?.plan == plan)
        #expect(healedIDs == [active.id])
    }

    @Test("The visible prompt includes the latest finished reply only for its chat",
          arguments: [AppLanguage.english, .russian])
    func currentReplyOnly(language: AppLanguage) throws {
        let replies = [
            Message(role: .assistant, content: "Earlier response", isFinished: true),
            Message(role: .assistant, content: "Exact completed reply\nwith its second line", isFinished: true),
            Message(role: .assistant, content: "", isFinished: true),
            Message(role: .assistant, content: "Unfinished stream"),
            Message(role: .user, content: "Later user question", isFinished: true),
        ]
        let a = GoalContext(chatID: "A", projectPath: "/fixture")
        let b = GoalContext(chatID: "B", projectPath: "/fixture")
        let reply = try #require(GoalPanelReply(sessionID: "A", messages: replies))
        let goalA = UserGoal(title: "Fixture goal A", chatID: "A")
        let goalB = UserGoal(title: "Fixture goal B", chatID: "B")
        let heading = language == .russian ? "Последний ответ модели" : "Model's last answer"

        let own = GoalPanelContent.prompt(for: goalA, context: a, reply: reply, language: language)
        #expect(own.contains("Fixture goal A"))
        #expect(own.hasSuffix("\(heading):\nExact completed reply\nwith its second line"))
        #expect(!own.contains("Earlier response"))
        #expect(!own.contains("Unfinished stream"))
        #expect(!own.contains("Later user question"))

        let stale = GoalPanelContent.prompt(for: goalB, context: b, reply: reply, language: language)
        #expect(stale.contains("Fixture goal B"))
        #expect(!stale.contains(heading))
        #expect(!stale.contains("Exact completed reply"))
        let project = GoalContext(projectPath: "/fixture")
        #expect(!GoalPanelContent.prompt(for: goalB, context: project, reply: reply, language: language)
            .contains(heading))
    }

    @Test("Without a finished text reply the panel omits the reply section")
    func noReply() {
        let messages = [
            Message(role: .assistant, content: "Only partial"),
            Message(role: .assistant, content: "", isFinished: true),
            Message(role: .system, content: "Fixture only", isFinished: true),
        ]
        let reply = GoalPanelReply(sessionID: "A", messages: messages)
        #expect(reply == nil)
        let goal = UserGoal(title: "Fixture goal", chatID: "A")
        let prompt = GoalPanelContent.prompt(
            for: goal, context: GoalContext(chatID: "A"), reply: reply, language: .english
        )
        #expect(!prompt.contains("Model's last answer"))
    }
}
