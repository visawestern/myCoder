import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Slash command execution + session goal (plan Раздел 5 Блок 1/3)")
struct SlashCommandExecutorTests {

    @Test func goalWithArgumentCreatesGoal() {
        let exec = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/goal improve chat perf") == .goal(.create(title: "improve chat perf")))
    }

    @Test func goalWithoutArgumentListsGoals() {
        let exec = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/goal") == .goal(.list))
    }

    @Test func goalLifecycleSubcommands() {
        let exec = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/goal start") == .goal(.start))
        #expect(exec.execute("/goal pause") == .goal(.pause))
        #expect(exec.execute("/goal resume") == .goal(.resume))
        #expect(exec.execute("/goal delete") == .goal(.delete(index: nil)))
    }

    @Test func planEntersPlanMode() {
        #expect(SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in }).execute("/plan") == .enterPlanMode)
    }

    @Test func commitOpensComposerWhenGitPresent() {
        #expect(SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in }).execute("/commit") == .openCommitComposer)
    }

    @Test func gitCommandsFailCleanlyWithoutRepo() {
        let exec = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/commit") == .gitRequiredError(command: "commit"))
        #expect(exec.execute("/pr") == .gitRequiredError(command: "pr"))
        #expect(exec.execute("/review") == .gitRequiredError(command: "review"))
    }

    @Test func nonGitCommandsWorkWithoutRepo() {
        let exec = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        if case .injectInstruction = exec.execute("/explain foo") {} else {
            Issue.record("expected injectInstruction")
        }
    }

    @Test func instructionAndCustomTemplateKeepLiteralArgumentBytesWithoutRunningAnything() throws {
        let literal = "  first {{argument}}\n\tsecond  "
        let executor = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        for command in ["explain", "fix", "refactor", "document", "debug"] {
            guard case let .injectInstruction(prompt) = executor.execute("/\(command)\n" + literal) else {
                Issue.record("Expected model instruction for \(command)")
                continue
            }
            #expect(prompt.utf8.suffix(literal.utf8.count).elementsEqual(literal.utf8))
        }
        #expect(executor.execute("/goal   existing task  ") == .goal(.create(title: "existing task")))

        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-literal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { do { try FileManager.default.removeItem(at: home) } catch { Issue.record(error) } }
        try CommandFileManager.create(name: "literal-topic", description: "", template: "{{input}}",
                                      homeDirectory: home)
        let custom = SlashCommand(id: "custom.fixture", name: "literal-topic", description: "",
            kind: .custom(path: CommandFileManager.fileURL(name: "literal-topic", homeDirectory: home).path),
            icon: "terminal")
        let customExecutor = SlashCommandExecutor(hasGitRepo: false, commands: [custom], homeDirectory: home,
                                                  customIsEnabled: { _ in true }, recordUsage: { _ in })
        guard case let .injectInstruction(prompt) = customExecutor.execute("/literal-topic " + literal) else {
            Issue.record("Expected literal template expansion"); return
        }
        #expect(prompt.utf8.elementsEqual(literal.utf8))
    }

    @Test func unknownCommandListsAvailable() {
        let exec = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        let action = exec.execute("/nonexistent")
        if case .unknownCommand(let name, let available) = action {
            #expect(name == "nonexistent")
            #expect(available.contains("goal"))
            #expect(available.contains("verify"))
        } else {
            Issue.record("expected unknownCommand, got \(action)")
        }
    }

    @Test func nonCommandTextPassesThrough() {
        #expect(SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in }).execute("hello there") == .passthrough("hello there"))
    }

    @Test func localCommandsDoNotBecomeModelInstructions() {
        let exec = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/test") == .projectCommand(.test, ""))
        #expect(exec.execute("/verify") == .projectCommand(.verify, ""))
        #expect(exec.execute("/todo") == .projectCommand(.todo, ""))
        #expect(exec.execute("/summarize") == .summarizeConversation)
    }

    @Test func compactCommandMapsToCompactionAction() {
        let exec = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        #expect(exec.execute("/compact") == .compactConversation)
        // Compaction must never be sent to the model as raw text.
        if case .injectInstruction = exec.execute("/compact") {
            Issue.record("/compact must not inject an instruction")
        }
    }

    @Test func executingCommandRecordsUsage() {
        var firstUsage: [String] = []
        var secondUsage: [String] = []
        let home = FileManager.default.temporaryDirectory
        let first = SlashCommandExecutor(hasGitRepo: true, homeDirectory: home,
                                         recordUsage: { firstUsage.append($0) })
        let second = SlashCommandExecutor(hasGitRepo: false, homeDirectory: home,
                                          recordUsage: { secondUsage.append($0) })
        #expect(first.execute("/goal x") == .goal(.create(title: "x")))
        #expect(firstUsage == ["goal"])
        #expect(secondUsage.isEmpty)
        #expect(first.execute("plain text") == .passthrough("plain text"))
        #expect(first.execute("/nonexistent") == .unknownCommand(
            name: "nonexistent", available: SlashCommandRegistry.builtInCommands.map(\.name).sorted()))
        #expect(firstUsage == ["goal"])
        // Preserve historical behavior: a parsed Git command is recorded
        // before the existing no-repository rejection.
        #expect(second.execute("/commit") == .gitRequiredError(command: "commit"))
        #expect(secondUsage == ["commit"])
        #expect(firstUsage == ["goal"])
    }

    // MARK: - Session goal

    @Test func applySetGoalStoresText() {
        let goal = SessionGoalLogic.apply(action: .setSessionGoal("ship v2"), current: nil)
        #expect(goal?.text == "ship v2")
    }

    @Test func applyEmptyGoalClears() {
        let existing = SessionGoal(text: "old")
        #expect(SessionGoalLogic.apply(action: .setSessionGoal(""), current: existing) == nil)
    }

    @Test func applyOtherActionKeepsCurrent() {
        let existing = SessionGoal(text: "keep")
        #expect(SessionGoalLogic.apply(action: .enterPlanMode, current: existing) == existing)
    }

    @Test func badgeLabelTruncatesLongGoal() {
        let short = SessionGoalLogic.badgeLabel(for: SessionGoal(text: "fix bug"))
        #expect(short == "🎯 fix bug")
        let long = SessionGoalLogic.badgeLabel(for: SessionGoal(text: String(repeating: "x", count: 60)))
        #expect(long?.hasSuffix("…") == true)
        #expect(SessionGoalLogic.badgeLabel(for: nil) == nil)
    }

    @Test func sessionGoalCodableRoundTrip() throws {
        let goal = SessionGoal(text: "goal", setAt: Date(timeIntervalSince1970: 1000))
        let data = try JSONEncoder().encode(goal)
        let decoded = try JSONDecoder().decode(SessionGoal.self, from: data)
        #expect(decoded == goal)
    }
}
