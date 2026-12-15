import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Records git calls and answers them with a script. A lock keeps it safe
/// inside the @Sendable dependency closure.
private final class GitScript: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    private let handler: ([String]) throws -> String

    init(handler: @escaping ([String]) throws -> String) {
        self.handler = handler
    }

    func run(_ arguments: [String]) throws -> String {
        lock.lock()
        calls.append(arguments)
        lock.unlock()
        return try handler(arguments)
    }

    func recorded() -> [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

/// The service asks git to write the patch with `--output=<file>`; the fake
/// git writes the scripted text there (audit 2026-12-11, F23).
private func writePatch(_ arguments: [String], _ text: String) -> String {
    if let output = arguments.first(where: { $0.hasPrefix("--output=") }) {
        try? text.write(toFile: String(output.dropFirst("--output=".count)),
                        atomically: true, encoding: .utf8)
    }
    return ""
}

@Suite("Worktree merge")
struct WorktreeMergeServiceTests {

    private let worktree = URL(fileURLWithPath: "/tmp/wt")
    private let repo = URL(fileURLWithPath: "/tmp/repo")

    private func dependencies(git: GitScript,
                              tests: WorktreeMergeService.TestOutcome = .passed("ok"))
        -> WorktreeMergeService.Dependencies {
        WorktreeMergeService.Dependencies(
            runGit: { arguments, _ in try git.run(arguments) },
            runTests: { _ in tests }
        )
    }

    private func happyGit() -> GitScript {
        GitScript { arguments in
            if arguments.first == "diff" { return writePatch(arguments, "patch\n") }
            return ""
        }
    }

    @Test("a clean apply with passing tests merges")
    func mergeSucceeds() async {
        let git = happyGit()
        let service = WorktreeMergeService(dependencies: dependencies(git: git))
        #expect(await service.merge(worktree: worktree, into: repo) == .merged)
        let calls = git.recorded().map { $0.first ?? "" }
        #expect(calls.contains("apply"))
        // No reverse apply on success.
        #expect(!git.recorded().contains { $0.count > 1 && $0[1] == "-R" })
    }

    @Test("an apply conflict changes nothing")
    func conflict() async {
        let git = GitScript { arguments in
            if arguments.first == "diff" { return writePatch(arguments, "patch\n") }
            if arguments.count > 1 && arguments[1] == "--check" {
                throw NSError(domain: "git", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "patch does not apply"])
            }
            return ""
        }
        let service = WorktreeMergeService(dependencies: dependencies(git: git))
        let result = await service.merge(worktree: worktree, into: repo)
        #expect(result == .conflict("patch does not apply"))
        // The real apply never ran (only the --check probe did).
        #expect(!git.recorded().contains { $0.first == "apply" && $0.count > 1 && $0[1] != "--check" })
    }

    @Test("failing tests reverse the apply")
    func testsFail() async {
        let git = happyGit()
        let service = WorktreeMergeService(
            dependencies: dependencies(git: git, tests: .failed("2 tests failed")))
        #expect(await service.merge(worktree: worktree, into: repo) == .testsFailed("2 tests failed"))
        #expect(git.recorded().contains { $0.count > 1 && $0[0] == "apply" && $0[1] == "-R" })
    }

    @Test("a failed reverse apply is reported, not hidden")
    func rollbackFails() async {
        let git = GitScript { arguments in
            if arguments.first == "diff" { return writePatch(arguments, "patch\n") }
            if arguments.count > 1 && arguments[1] == "-R" {
                throw NSError(domain: "git", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "cannot reverse"])
            }
            return ""
        }
        let service = WorktreeMergeService(
            dependencies: dependencies(git: git, tests: .failed("red")))
        guard case .rollbackFailed(let text) = await service.merge(worktree: worktree, into: repo) else {
            Issue.record("expected rollbackFailed")
            return
        }
        #expect(text.contains("cannot reverse"))
        #expect(text.contains("red"))
    }

    @Test("no test runner is reported as unchecked, never as green")
    func noTestRunner() async {
        let git = happyGit()
        let service = WorktreeMergeService(
            dependencies: dependencies(git: git, tests: .skipped("no test runner detected")))
        #expect(await service.merge(worktree: worktree, into: repo)
            == .mergedWithoutTests("no test runner detected"))
    }

    @Test("an empty diff is a no-op merge")
    func emptyDiff() async {
        let git = GitScript { arguments in
            arguments.first == "diff" ? writePatch(arguments, "   \n") : ""
        }
        let service = WorktreeMergeService(dependencies: dependencies(git: git))
        #expect(await service.merge(worktree: worktree, into: repo) == .merged)
        #expect(!git.recorded().contains { $0.first == "apply" })
    }
}
