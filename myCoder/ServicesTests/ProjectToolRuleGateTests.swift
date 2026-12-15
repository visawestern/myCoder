import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// The project's own rules must be enforced BEFORE a tool runs: a rule such as
/// "only git commit and git push" has to reject checkout/status/branch instead
/// of merely asking the user to approve them.
@Suite("Project tool rule gate — project instructions block forbidden calls")
struct ProjectToolRuleGateTests {

    private func makeRoot(rules: String? = nil) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rule-gate-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let rules {
            try rules.write(to: url.appendingPathComponent("AGENTS.md"),
                            atomically: true, encoding: .utf8)
        }
        return url
    }

    private func call(_ name: String, _ arguments: [String: String] = [:]) -> WebToolCall {
        WebToolCall(name: name, arguments: arguments)
    }

    private func run(_ command: String) -> WebToolCall {
        call("run_command", ["command": command])
    }

    // MARK: - Git allow-lists

    @Test func gitAllowListBlocksEveryOtherGitAction() throws {
        let root = try makeRoot(rules: """
        # Git
        - You may run only git commit and git push. No other git commands.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_push"),
                                            projectRoot: root.path) == nil)

        for forbidden in [
            call("git_checkout", ["branch": "main"]),
            call("git_status"),
            call("git_branch", ["branch": "x"]),
            call("git_branch", ["branch": "x", "create": "true"]),
            run("git checkout main"),
            run("git status")
        ] {
            let refusal = try #require(ProjectToolRuleGate.refusal(
                call: forbidden, projectRoot: root.path),
                "должно быть отклонено: \(forbidden.name) \(forbidden.arguments)")
            #expect(refusal.contains("project rule"), "причина называет правило проекта")
            #expect(refusal.contains("AGENTS.md"), "причина называет файл правила")
            #expect(refusal.contains("not executed"), "модель видит, что вызов не выполнен")
        }

        #expect(ProjectToolRuleGate.refusal(call: run("git commit -m 'x'"),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: run("npm test"),
                                            projectRoot: root.path) == nil,
                "правило про git не запрещает команды вне git")
    }

    @Test func russianAllowListIsEnforced() throws {
        let root = try makeRoot(rules: """
        # Git
        - В git разрешено только commit и push, ничего больше.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_push"),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_status"),
                                            projectRoot: root.path) != nil)
    }

    @Test func otherThanAllowListIsEnforced() throws {
        let root = try makeRoot(rules: """
        # Git
        - No git commands other than commit and push.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
    }

    @Test func doNotUseGitExceptIsAnAllowList() throws {
        let root = try makeRoot(rules: """
        # Git
        - Do not use git except commit and push.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
    }

    @Test func backtickedGitAllowListIsEnforced() throws {
        let root = try makeRoot(rules: """
        # Git
        - Only `git commit` and `git push` are allowed.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
    }

    // MARK: - Deny-lists

    @Test func explicitGitDenyBlocksOnlyNamedCommands() throws {
        let root = try makeRoot(rules: """
        # Git
        - Never run git checkout or git reset --hard.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: run("git reset --hard HEAD~1"),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_status"),
                                            projectRoot: root.path) == nil)
    }

    @Test func notAllowedSentenceIsADenyRule() throws {
        let root = try makeRoot(rules: """
        # Git
        - git checkout is not allowed.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_status"),
                                            projectRoot: root.path) == nil)
    }

    @Test func shellDenyListBlocksCommandAndGitClean() throws {
        let root = try makeRoot(rules: """
        # Commands
        - Never run `rm -rf` or `git clean -fdx`.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: run("rm -rf build"),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: run("git clean -fdx"),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: run("rm build"),
                                            projectRoot: root.path) == nil,
                "запрещён именно rm -rf, а не любой rm")
    }

    @Test func toolDenyListBlocksCanonicalNameAndAlias() throws {
        let root = try makeRoot(rules: """
        # Tools
        - Do not use write_file.
        - Do not use `Bash`.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(
            call: call("write_file", ["path": "a.txt", "content": "x"]),
            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: run("echo hi"),
                                            projectRoot: root.path) != nil,
                "алиас Bash канонизируется в run_command")
        #expect(ProjectToolRuleGate.refusal(
            call: call("read_file", ["path": "a.txt"]),
            projectRoot: root.path) == nil)
    }

    // MARK: - Shell allow-lists

    @Test func shellAllowListBlocksOtherCommandsAndChainedCommands() throws {
        let root = try makeRoot(rules: """
        # Commands
        - Only `npm test` and `npm run build` are allowed.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: run("npm test"),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: run("npm run build"),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: run("npm publish"),
                                            projectRoot: root.path) != nil)
        #expect(ProjectToolRuleGate.refusal(call: run("npm test; rm -rf /"),
                                            projectRoot: root.path) != nil,
                "цепочка не проходит по первому разрешённому сегменту")
        #expect(ProjectToolRuleGate.refusal(call: run("git status"),
                                            projectRoot: root.path) != nil)
        // Правило про shell-команды не запрещает прямой read-only git-инструмент.
        #expect(ProjectToolRuleGate.refusal(call: call("git_status"),
                                            projectRoot: root.path) == nil)
    }

    // MARK: - False positives and missing files

    @Test func documentationWithoutCueIsNotARule() throws {
        let root = try makeRoot(rules: """
        # Git
        - Commit messages must be imperative.
        - Use `git checkout` to switch branches.
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_commit", ["message": "x"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) == nil)
    }

    @Test func fencedExamplesAreNotRules() throws {
        let root = try makeRoot(rules: """
        ```
        - Never run git checkout
        ```
        """)
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) == nil)
    }

    @Test func missingInstructionFileAllowsEverything() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(ProjectToolRuleGate.refusal(call: call("git_checkout", ["branch": "main"]),
                                            projectRoot: root.path) == nil)
        #expect(ProjectToolRuleGate.refusal(call: run("rm -rf build"),
                                            projectRoot: root.path) == nil)
    }

    // MARK: - Executor integration

    @Test func executorRejectsBeforeAnySideEffectOnBothPaths() async throws {
        let root = try makeRoot(rules: """
        # Git
        - You may run only git commit and git push.
        """)
        defer { try? FileManager.default.removeItem(at: root) }
        let executor = ProjectWebToolExecutor(projectRoot: root.path, accessLevel: .fullAccess)

        let normal = await executor.execute(call("git_checkout", ["branch": "main"]))
        #expect(normal.contains("project rule"))
        #expect(normal.contains("not executed"))
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path),
                "заблокированный git checkout не должен создать репозиторий")

        let approved = await executor.execute(
            call("git_checkout", ["branch": "main"]), userApproved: true)
        #expect(approved.contains("project rule"),
                "одобрение пользователя не отменяет правило проекта")
    }
}
