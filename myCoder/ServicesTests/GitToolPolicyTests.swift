import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Host-level git policy (owner directive 2026-12-07): `commit`, `push` and
/// `init` are the only git actions an agent may run on its own. Everything
/// that can change HEAD, the working tree or history needs DIRECT user
/// permission in this dialogue — the orchestrator and project rules cannot
/// grant it. Git through `run_command` is disabled completely so the policy
/// cannot be bypassed with a shell spelling.
@Suite("Git tool policy — free commit/push/init, guarded checkout, no shell git")
struct GitToolPolicyTests {

    private func call(_ name: String, _ arguments: [String: String] = [:]) -> WebToolCall {
        WebToolCall(name: name, arguments: arguments)
    }

    private func run(_ command: String) -> WebToolCall {
        call("run_command", ["command": command])
    }

    // MARK: - Free git actions

    @Test func commitPushInitAndReadOnlyAreFree() {
        let free = [
            call("git_status"),
            call("git_diff"),
            call("git_log"),
            call("git_commit", ["message": "x"]),
            call("git_push", ["remote": "origin", "branch": "main"]),
            call("git_init"),
            call("git_branch", ["branch": "feature"]),
        ]
        for item in free {
            #expect(GitToolPolicy.decision(for: item) == .allowed,
                    "\(item.name) should be free, got \(GitToolPolicy.decision(for: item))")
            #expect(GitToolPolicy.refusal(call: item, hasDirectUserApproval: false) == nil)
        }
    }

    // MARK: - Guarded git actions

    @Test func checkoutPullAndBranchCreateNeedDirectUserApproval() {
        let guarded = [
            call("git_checkout", ["branch": "main"]),
            call("git_pull", ["remote": "origin", "branch": "main"]),
            call("git_branch", ["branch": "feature", "create": "true"]),
        ]
        for item in guarded {
            #expect(GitToolPolicy.decision(for: item) == .requiresDirectUserApproval,
                    "\(item.name) must need direct approval")
            #expect(GitToolPolicy.refusal(call: item, hasDirectUserApproval: false) != nil,
                    "\(item.name) must be refused without direct approval")
            #expect(GitToolPolicy.refusal(call: item, hasDirectUserApproval: true) == nil,
                    "\(item.name) may run after direct approval")
        }
    }

    @Test func checkoutRefusalNamesTheRuleAndManualRepair() throws {
        let text = try #require(GitToolPolicy.refusal(
            call: call("git_checkout", ["branch": "main"]),
            hasDirectUserApproval: false))
        #expect(text.contains("direct permission"), "must require direct permission")
        #expect(text.contains("orchestrator"), "must say the orchestrator cannot approve")
        #expect(text.contains("checkout"), "must name checkout")
        #expect(text.contains("manually"), "must forbid checkout-based file restore")
        #expect(text.contains("one file at a time"), "must repair files one at a time")
        #expect(text.contains("not executed"), "model must know nothing ran")
    }

    @Test func checkoutOfAFileIsBlockedEvenWithApproval() {
        for branch in [".", "..", "--", "-f", "src/main.swift"] {
            let item = call("git_checkout", ["branch": branch])
            #expect(GitToolPolicy.decision(for: item) == .blockedFileRestore,
                    "\(branch) looks like a file restore, not a branch")
            #expect(GitToolPolicy.refusal(call: item, hasDirectUserApproval: true) != nil,
                    "file restore via checkout stays blocked even after approval")
        }
    }

    // MARK: - Shell git is fully disabled

    @Test func everyShellGitSpellingIsBlocked() {
        let commands = [
            "git status",
            "git checkout main",
            "git -C . checkout main",
            "/usr/bin/git reset --hard",
            "sudo git clean -fdx",
            "env GIT_DIR=. git checkout main",
            "GIT_DIR=. git checkout main",
            "xargs git checkout",
            "command git checkout main",
            "bash -c 'git checkout main'",
            "sh -c \"git reset --hard\"",
            "echo $(git checkout main)",
            "echo `git status`",
            "npm test && git checkout main",
        ]
        for command in commands {
            #expect(GitToolPolicy.isShellGitCommand(command),
                    "must detect git in: \(command)")
            let result = run(command)
            #expect(GitToolPolicy.decision(for: result) == .blockedFromShell,
                    "shell git must be blocked: \(command)")
            let refusal = GitToolPolicy.refusal(call: result, hasDirectUserApproval: true)
            #expect(refusal != nil, "shell git must stay blocked even after approval")
            #expect(refusal?.contains("git_status") == true,
                    "refusal must point to the git tools")
            #expect(refusal?.contains("not executed") == true)
        }
    }

    @Test func ordinaryShellMentionsOfGitAreNotBlocked() {
        let commands = [
            "npm test",
            "ls -la",
            "grep -rn \"git\" Sources",
            "echo use git commit for that",
        ]
        for command in commands {
            #expect(!GitToolPolicy.isShellGitCommand(command),
                    "mentioning git is not calling git: \(command)")
            #expect(GitToolPolicy.refusal(call: run(command), hasDirectUserApproval: false) == nil)
        }
    }

    // MARK: - Access gate and executor

    @Test func accessGateGatesDestructiveGitEvenAtFullAccess() {
        #expect(WebToolAccessGate.permission(
            for: call("git_checkout", ["branch": "main"]), accessLevel: .fullAccess)
            == .requireApproval)
        #expect(WebToolAccessGate.permission(
            for: call("git_pull"), accessLevel: .fullAccess) == .requireApproval)
        #expect(WebToolAccessGate.permission(
            for: call("git_branch", ["branch": "x", "create": "true"]),
            accessLevel: .fullAccess) == .requireApproval)
        #expect(WebToolAccessGate.permission(
            for: call("git_commit", ["message": "x"]), accessLevel: .fullAccess) == .allow)
        #expect(WebToolAccessGate.permission(
            for: call("git_push"), accessLevel: .fullAccess) == .allow)
        #expect(WebToolAccessGate.permission(
            for: call("git_init"), accessLevel: .fullAccess) == .allow)
        if case .blocked(let reason) = WebToolAccessGate.permission(
            for: run("git status"), accessLevel: .fullAccess) {
            #expect(reason.contains("git_status"))
        } else {
            Issue.record("shell git must be a hard block, not an approval")
        }
    }

    @Test func executorBlocksShellGitEvenWithApproval() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)

        let result = await executor.execute(run("git init"), userApproved: true)
        #expect(result.contains("not executed"))
        #expect(result.contains("git_init"), "must recommend the dedicated git tool")
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path),
                "blocked shell git must not create a repository")
    }

    @Test func executorRequiresApprovalForCheckoutWithoutProjectRules() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)

        let refused = await executor.execute(call("git_checkout", ["branch": "main"]))
        #expect(refused.contains("direct permission"))
        #expect(refused.contains("not executed"))

        let approved = await executor.execute(
            call("git_checkout", ["branch": "main"]), userApproved: true)
        #expect(!approved.contains("direct permission"),
                "direct approval must reach git; got: \(approved)")
    }

    // MARK: - Orchestrator cannot approve it

    @Test func orchestratorNeverAutoApprovesDestructiveGit() {
        for tool in ["git_checkout", "git_pull", "git_branch"] {
            let approval = PendingToolApproval(
                callID: "c1", tool: tool,
                message: "Tool: \(tool)\nRisk: DESTRUCTIVE — changes the working tree.",
                isDestructive: true)
            #expect(OrchestratorAutoAnswerLogic.isCriticalApproval(approval),
                    "\(tool) must stay with the user")
        }
        let commit = PendingToolApproval(
            callID: "c2", tool: "git_commit",
            message: "Tool: git_commit\nCreates a commit.", isDestructive: false)
        #expect(!OrchestratorAutoAnswerLogic.isCriticalApproval(commit),
                "commit is free and may be auto-approved")
    }

    @Test func orchestratorTextRuleCoversGitSwitchRequests() {
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("git checkout main"))
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("Switch branch to feature"))
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("переключить ветку на main"))
        #expect(OrchestratorAutoAnswerLogic.isCriticalText("git reset --hard"))
    }

    @Test func projectRuleCannotAllowGuardedGit() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try """
        # Git
        - git checkout is allowed.
        - git pull is allowed.
        """.write(to: root.appendingPathComponent("AGENTS.md"),
                  atomically: true, encoding: .utf8)
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)

        let checkout = await executor.execute(call("git_checkout", ["branch": "main"]))
        #expect(checkout.contains("direct permission"),
                "a project rule cannot loosen the host git policy")
        #expect(checkout.contains("not executed"))

        let pull = await executor.execute(call("git_pull"))
        #expect(pull.contains("direct permission"))
    }

    @Test func policyTextReachesNativeAndWebPrompts() {
        #expect(HarnessPromptQuality.gitSafety.contains("git_checkout"))
        #expect(HarnessPromptQuality.gitSafety.contains("direct permission"))
        #expect(HarnessPromptQuality.gitSafety.contains("run_command"))
        #expect(HarnessPromptQuality.gitSafety.contains("one file at a time"))
        #expect(HarnessPromptQuality.compactGitGuardrail.contains("git_checkout"))
        #expect(HarnessPromptQuality.compactGitGuardrail.contains("run_command"))
        #expect(HarnessPromptQuality.compactGitGuardrail.contains("one file at a time"))
    }

    @Test func gitInitAliasResolvesToTheDedicatedTool() {
        #expect(WebToolProtocolEmulator.canonicalToolName("init_repo") == "git_init")
        #expect(GitToolPolicy.decision(for: call("git_init")) == .allowed)
    }

    @Test func dedicatedGitToolsUseRealGitAndInitCreatesRepository() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        // The dedicated tool must talk to the real local git, not a PATH
        // wrapper that may forbid even `git init` (free per host policy).
        #expect(ProjectWebToolExecutor.gitStatusCommand().hasPrefix("/usr/bin/git "))
        #expect(ProjectWebToolExecutor.gitInitCommand().hasPrefix("/usr/bin/git "))
        let executor = ProjectWebToolExecutor(
            projectRoot: root.path, accessLevel: .fullAccess)
        let result = await executor.execute(call("git_init"))
        #expect(FileManager.default.fileExists(
            atPath: root.appendingPathComponent(".git").path),
            "git_init must create a repository; got: \(result)")
        let status = await executor.execute(call("git_status"))
        #expect(!status.contains("BLOCKED"),
                "git_status must reach real git; got: \(status)")
    }

    // MARK: - Helpers

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("git-policy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
