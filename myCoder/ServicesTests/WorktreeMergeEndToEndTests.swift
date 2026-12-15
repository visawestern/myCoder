import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// End-to-end of the worktree machinery on a real repository: a worker edits
/// in its own worktree, the verified diff is merged into the checkout, and a
/// failing test run rolls the checkout back.
@Suite("Worktree merge end-to-end", .serialized)
struct WorktreeMergeEndToEndTests {

    private func makeRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("worktree-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        _ = try GitRepository.run(["init", "-b", "main"], in: dir.path)
        _ = try GitRepository.run(["config", "user.email", "tests@example.com"], in: dir.path)
        _ = try GitRepository.run(["config", "user.name", "Tests"], in: dir.path)
        try "# repo".write(to: dir.appendingPathComponent("README.md"),
                           atomically: true, encoding: .utf8)
        _ = try GitRepository.run(["add", "."], in: dir.path)
        _ = try GitRepository.run(["commit", "-m", "init"], in: dir.path)
        return dir
    }

    private func cleanup(_ repo: URL) {
        _ = try? GitRepository.run(["worktree", "prune"], in: repo.path)
        try? FileManager.default.removeItem(at: repo)
    }

    private func service(tests: WorktreeMergeService.TestOutcome) -> WorktreeMergeService {
        WorktreeMergeService(dependencies: WorktreeMergeService.Dependencies(
            runGit: { arguments, directory in
                try GitRepository.run(arguments, in: directory)
            },
            runTests: { _ in tests }
        ))
    }

    @Test("a worker change is merged into the checkout")
    func mergeWorkerChange() async throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }
        let worktree = try WorktreeService.create(repoRoot: repo, name: "e2e merge")
        defer { try? WorktreeService.remove(repoRoot: repo, path: worktree, force: true) }

        try "let worker = true\n".write(
            to: worktree.appendingPathComponent("Worker.swift"),
            atomically: true, encoding: .utf8)

        let result = await service(tests: .passed("ok")).merge(worktree: worktree, into: repo)
        #expect(result == .merged)
        #expect(FileManager.default.fileExists(
            atPath: repo.appendingPathComponent("Worker.swift").path))
    }

    @Test("failing tests roll the checkout back")
    func failedTestsRollBack() async throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }
        let worktree = try WorktreeService.create(repoRoot: repo, name: "e2e rollback")
        defer { try? WorktreeService.remove(repoRoot: repo, path: worktree, force: true) }

        try "let worker = false\n".write(
            to: worktree.appendingPathComponent("Worker.swift"),
            atomically: true, encoding: .utf8)

        let result = await service(tests: .failed("red")).merge(worktree: worktree, into: repo)
        #expect(result == .testsFailed("red"))
        #expect(!FileManager.default.fileExists(
            atPath: repo.appendingPathComponent("Worker.swift").path))
        // The tracked file is untouched too. (The worktree directory itself is
        // untracked in a bare test repo without .mycoder/ in .gitignore, so
        // check the files that matter, not the whole status.)
        let status = try GitRepository.run(["status", "--porcelain"], in: repo.path)
        #expect(!status.contains("Worker.swift"))
        #expect(!status.contains("README.md"))
    }
}
