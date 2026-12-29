import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// E08 (FEATURE_TEST_REPORT): /plan, /commit, /pr, /review, /context were
/// NO-OPs — ChatPanelView fell through and sent the raw command text to the
/// model (Раздел 5 п.12-16). Each must now produce a REAL side effect:
///   п.12 /plan → switch to plan agent mode
///   п.13 /review → open the review dialog for the pending diff
///   п.15 /commit → open the commit composer
///   п.16 /pr → create a PR (or publish wizard when no remote exists)
///   п.23 /context → show workspace/branch/model/provider context in chat
///   п.14 /test → run a local project action after approval
@MainActor
@Suite("E08 — slash commands dispatch real side effects")
struct E08SlashCommandDispatchTests {

    private func context(
        hasGitRepo: Bool = true,
        hasRemote: Bool = false,
        branch: String? = "main",
        modelID: String = "gpt-4o",
        providerID: String = "openai",
        agentMode: String = "build",
        workspacePath: String? = "/tmp/proj",
        testRunner: String? = nil,
        changedFileCount: Int = 3
    ) -> SlashDispatchContext {
        SlashDispatchContext(
            hasGitRepo: hasGitRepo,
            hasRemote: hasRemote,
            branch: branch,
            modelID: modelID,
            providerID: providerID,
            agentMode: agentMode,
            workspacePath: workspacePath,
            testRunner: testRunner,
            changedFileCount: changedFileCount
        )
    }

    // MARK: /plan (п.12)

    @Test("/plan switches to plan agent mode, never sends text")
    func planSwitchesAgentMode() {
        let effects = SlashCommandDispatcher.effects(for: .enterPlanMode, context: context())
        #expect(effects.contains(.setAgentMode("plan")))
        #expect(!effects.contains(where: { if case .injectInstruction = $0 { return true }; return false }))
        #expect(effects.contains(.clearInput))
    }

    // MARK: /commit (п.15)

    @Test("/commit opens the commit composer when git repo exists")
    func commitOpensComposer() {
        let effects = SlashCommandDispatcher.effects(for: .openCommitComposer, context: context())
        #expect(effects.contains(.openGitAction(.openCommitComposer)))
        #expect(!effects.contains(where: { if case .injectInstruction = $0 { return true }; return false }))
    }

    // MARK: /pr (п.16)

    @Test("/pr with a remote opens the pull request dialog")
    func prWithRemoteOpensPRDialog() {
        let effects = SlashCommandDispatcher.effects(for: .createPullRequest, context: context(hasRemote: true))
        #expect(effects.contains(.openGitAction(.createPullRequest)))
    }

    @Test("/pr without a remote opens the publish wizard instead")
    func prWithoutRemoteOpensPublishWizard() {
        let effects = SlashCommandDispatcher.effects(for: .createPullRequest, context: context(hasRemote: false))
        #expect(effects.contains(.openGitAction(.openPublishWizard)))
    }

    @Test("/pr never sends raw command text")
    func prNeverSendsText() {
        let effects = SlashCommandDispatcher.effects(for: .createPullRequest, context: context(hasRemote: true))
        #expect(!effects.contains(where: { if case .injectInstruction = $0 { return true }; return false }))
    }

    @Test("Parsed /commit and /pr select exactly one explicit confirmation route, never a model instruction")
    func parsedGitConfirmationRoutes() {
        let executor = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        let cases: [(String, Bool, GitUIAction)] = [
            ("/commit", false, .openCommitComposer), ("/commit", true, .openCommitComposer),
            ("/pr", false, .openPublishWizard), ("/pr", true, .createPullRequest)
        ]
        for (invocation, hasRemote, expected) in cases {
            let actual = SlashCommandDispatcher.effects(for: executor.execute(invocation), context: context(hasRemote: hasRemote))
            let dialogs = actual.compactMap { effect -> GitUIAction? in
                if case .openGitAction(let action) = effect { return action }
                return nil
            }
            #expect(dialogs == [expected])
            #expect(actual.contains(.clearInput))
            #expect(!actual.contains(where: { if case .injectInstruction = $0 { return true }; return false }))
        }
    }

    @Test("No real Git root refuses a confirmation route even when the caller passes a parsed Git action or a remote flag")
    func noGitRootDeniesDispatch() {
        let unavailable = SlashCommandExecutor(hasGitRepo: false, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        let available = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        for name in ["commit", "pr", "review"] {
            let invocation = "/" + name
            #expect(unavailable.execute(invocation) == .gitRequiredError(command: name))
            for hasRemote in [false, true] {
                let noGitContext = context(hasGitRepo: false, hasRemote: hasRemote)
                #expect(SlashCommandDispatcher.effects(for: available.execute(invocation), context: noGitContext) == [.clearInput])
            }
        }
    }

    // MARK: /review (п.13)

    @Test("/review opens the review dialog")
    func reviewOpensDialog() {
        let effects = SlashCommandDispatcher.effects(for: .requestReview, context: context())
        #expect(effects.contains(.openGitAction(.openReviewDialog)))
    }

    // MARK: /context (п.23)

    @Test("/context shows branch model and workspace in chat")
    func contextShowsDetails() {
        let effects = SlashCommandDispatcher.effects(for: .showContext, context: context(hasRemote: true, changedFileCount: 7))
        guard let message = effects.compactMap({ effect -> String? in
            if case .appendAssistantMessage(let text) = effect { return text }
            return nil
        }).first else {
            Issue.record("expected an assistant message"); return
        }
        #expect(message.contains("main"))
        #expect(message.contains("gpt-4o"))
        #expect(message.contains("/tmp/proj"))
        #expect(message.contains("7"))
        #expect(!effects.contains(where: { if case .injectInstruction = $0 { return true }; return false }))
    }

    // MARK: /test runner detection (п.14/36)

    @Test("test runner detected from Package.swift")
    func swiftRunnerDetected() {
        #expect(TestRunnerDetector.detect(in: "/p") { $0.hasSuffix("Package.swift") } == "swift test")
    }

    @Test("test runner detected from package.json")
    func npmRunnerDetected() {
        #expect(TestRunnerDetector.detect(in: "/p") { $0.hasSuffix("package.json") } == "npm test")
    }

    @Test("pytest detected from pytest.ini")
    func pytestRunnerDetected() {
        #expect(TestRunnerDetector.detect(in: "/p") { $0.hasSuffix("pytest.ini") } == "pytest")
    }

    @Test("no runner files → nil")
    func noRunnerDetected() {
        #expect(TestRunnerDetector.detect(in: "/p") { _ in false } == nil)
    }

    @Test("Project actions retain arguments instead of sending generated text")
    func localActions() {
        let executor = SlashCommandExecutor(hasGitRepo: true, homeDirectory: FileManager.default.temporaryDirectory, recordUsage: { _ in })
        for command in [BuiltInSlashCommand.test, .todo, .verify] {
            #expect(executor.execute("/\(command.name) Query") == .projectCommand(command, "Query"))
        }
    }
}
