import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Непокрытые ветви `GitHubCLIService` через DI-шов `runner`: успех и
/// commandFailed для createRepository/createPullRequest. Без реального Process.
@Suite("GitHub CLI — скриптованный runner")
struct GitHubCLIRunnerTests {

    private func runner(exitCode: Int32, output: String) -> GitHubCLIService.CommandRunner {
        { _, _, _, _, _ in
            GitHubCLIService.CommandResult(exitCode: exitCode, output: output)
        }
    }

    @Test("detect: нет gh → notInstalled; exit 0 → ready; exit != 0 → notAuthenticated")
    func detectBranches() async {
        let none = await GitHubCLIService.detect(ghExecutablePath: { nil }, runner: runner(exitCode: 0, output: ""))
        #expect(none.status == .notInstalled)
        #expect(none.ghPath == nil)

        let ready = await GitHubCLIService.detect(
            ghExecutablePath: { "/usr/bin/gh" }, runner: runner(exitCode: 0, output: ""))
        #expect(ready.status == .ready)

        let notAuth = await GitHubCLIService.detect(
            ghExecutablePath: { "/usr/bin/gh" }, runner: runner(exitCode: 1, output: ""))
        #expect(notAuth.status == .notAuthenticated)
        #expect(notAuth.ghPath == "/usr/bin/gh")
    }

    @Test("installViaHomebrew: нет brew → brewNotFound; exit != 0 → commandFailed; 0 → success")
    func installHomebrewBranches() async {
        do {
            try await GitHubCLIService.installViaHomebrew(brewExecutablePath: { nil }, runner: runner(exitCode: 0, output: ""))
            Issue.record("expected brewNotFound")
        } catch let error as GitHubCLIError {
            guard case .brewNotFound = error else {
                Issue.record("wrong error: \(error)")
                return
            }
        } catch {
            Issue.record("wrong type: \(error)")
        }

        do {
            try await GitHubCLIService.installViaHomebrew(
                brewExecutablePath: { "/opt/homebrew/bin/brew" },
                runner: runner(exitCode: 1, output: "brew failed"))
            Issue.record("expected commandFailed")
        } catch let error as GitHubCLIError {
            guard case .commandFailed(let msg) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(msg == "brew failed")
        } catch {
            Issue.record("wrong type: \(error)")
        }

        // Успех не бросает.
        try? await GitHubCLIService.installViaHomebrew(
            brewExecutablePath: { "/opt/homebrew/bin/brew" },
            runner: runner(exitCode: 0, output: "installed"))
    }

    @Test("createRepository: успех возвращает вывод")
    func createRepoSUCCESS() async throws {
        let out = try await GitHubCLIService.createRepository(
            ghPath: "/usr/bin/gh", repoName: "my-repo", isPublic: true,
            workspacePath: "/tmp", runner: runner(exitCode: 0, output: "https://github.com/x/my-repo"))
        #expect(out.contains("my-repo"))
    }

    @Test("createRepository: exit != 0 → commandFailed")
    func createRepoFailure() async {
        do {
            _ = try await GitHubCLIService.createRepository(
                ghPath: "/usr/bin/gh", repoName: "r", isPublic: false,
                workspacePath: "/tmp", runner: runner(exitCode: 1, output: "auth error"))
            Issue.record("expected commandFailed")
        } catch let error as GitHubCLIError {
            guard case .commandFailed(let msg) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(msg == "auth error")
        } catch {
            Issue.record("wrong type: \(error)")
        }
    }

    @Test("createPullRequest: тело добавляется в аргументы, успех")
    func createPRWithBody() async throws {
        let capturedArgs = SendableBox<[String]>([])
        let scripted: GitHubCLIService.CommandRunner = { _, args, _, _, _ in
            capturedArgs.set(args)
            return GitHubCLIService.CommandResult(exitCode: 0, output: "https://github.com/x/pull/1")
        }
        let out = try await GitHubCLIService.createPullRequest(
            ghPath: "/usr/bin/gh", title: "Title", body: "  Body text  ",
            workspacePath: "/tmp", runner: scripted)
        #expect(out.contains("pull/1"))
        #expect(capturedArgs.value.contains("Title"))
        #expect(capturedArgs.value.contains("Body text"))
        #expect(!capturedArgs.value.contains("  Body text  "))
    }

    @Test("createPullRequest: пустое тело не добавляет --body, exit != 0 → commandFailed")
    func createPREmptyBodyFailure() async {
        let capturedArgs = SendableBox<[String]>([])
        let scripted: GitHubCLIService.CommandRunner = { _, args, _, _, _ in
            capturedArgs.set(args)
            return GitHubCLIService.CommandResult(exitCode: 2, output: "no remote")
        }
        do {
            _ = try await GitHubCLIService.createPullRequest(
                ghPath: "/usr/bin/gh", title: "T", body: "   ",
                workspacePath: "/tmp", runner: scripted)
            Issue.record("expected commandFailed")
        } catch let error as GitHubCLIError {
            guard case .commandFailed(let msg) = error else {
                Issue.record("wrong error: \(error)")
                return
            }
            #expect(msg == "no remote")
            #expect(!capturedArgs.value.contains("--body"))
        } catch {
            Issue.record("wrong type: \(error)")
        }
    }
}
