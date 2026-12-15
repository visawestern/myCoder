import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("Worktree service", .serialized)
struct WorktreeServiceTests {

    private func makeRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("worktree-service-\(UUID().uuidString)", isDirectory: true)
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

    @Test("names are sanitized, capped and never empty")
    func sanitizedName() {
        #expect(WorktreeService.sanitizedName("Fix parser bug") == "Fix-parser-bug")
        #expect(WorktreeService.sanitizedName("a//b::c") == "a-b-c")
        #expect(WorktreeService.sanitizedName(String(repeating: "x", count: 200)).count
            == WorktreeService.maxNameLength)
        #expect(WorktreeService.sanitizedName("   ").hasPrefix("worker-"))
        // Cyrillic is not ASCII: it becomes a separator, and a name that is
        // nothing but separators falls back to a unique worker name.
        #expect(WorktreeService.sanitizedName("Волна работ").hasPrefix("worker-"))
    }

    @Test("a worktree is created, listed and removed")
    func createListRemove() throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }

        let path = try WorktreeService.create(repoRoot: repo, name: "unit one")
        defer { try? WorktreeService.remove(repoRoot: repo, path: path, force: true) }
        #expect(FileManager.default.fileExists(atPath: path.path))

        let listed = try WorktreeService.list(repoRoot: repo)
        let entry = try #require(listed.first { $0.path == path.path })
        #expect(entry.branch?.hasSuffix("mycoder/unit-one") == true)

        try WorktreeService.remove(repoRoot: repo, path: path)
        #expect(!FileManager.default.fileExists(atPath: path.path))
        #expect(try WorktreeService.list(repoRoot: repo).contains { $0.path == path.path } == false)
    }

    @Test("removing a worker drops its branch, so the same task can run again (F24)")
    func removeDropsWorkerBranchAndAllowsRerun() throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }

        let first = try WorktreeService.create(repoRoot: repo, name: "rerun")
        try WorktreeService.remove(repoRoot: repo, path: first, force: true)
        let branches = try GitRepository.run(["branch", "--list", "mycoder/rerun"], in: repo.path)
        #expect(branches.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let second = try WorktreeService.create(repoRoot: repo, name: "rerun")
        defer { try? WorktreeService.remove(repoRoot: repo, path: second, force: true) }
        #expect(FileManager.default.fileExists(atPath: second.path))
    }

    @Test("creating twice fails with alreadyExists")
    func duplicateCreate() throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }
        let path = try WorktreeService.create(repoRoot: repo, name: "dup")
        defer { try? WorktreeService.remove(repoRoot: repo, path: path, force: true) }

        #expect(throws: WorktreeService.WorktreeError.alreadyExists(path.path)) {
            try WorktreeService.create(repoRoot: repo, name: "dup")
        }
    }

    @Test("a dirty worktree needs force to be removed")
    func dirtyWorktree() throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }
        let path = try WorktreeService.create(repoRoot: repo, name: "dirty")
        try "change".write(to: path.appendingPathComponent("README.md"),
                           atomically: true, encoding: .utf8)

        #expect(throws: WorktreeService.WorktreeError.self) {
            try WorktreeService.remove(repoRoot: repo, path: path)
        }
        try WorktreeService.remove(repoRoot: repo, path: path, force: true)
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    @Test("a non-repository is refused")
    func invalidRepo() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-a-repo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        #expect(throws: WorktreeService.WorktreeError.invalidRepository(dir.standardizedFileURL.path)) {
            try WorktreeService.create(repoRoot: dir, name: "x")
        }
    }

    @Test("a failed git create leaves no directory or registration")
    func failedCreateCleansUp() throws {
        let repo = try makeRepo()
        defer { cleanup(repo) }
        let failing: WorktreeService.GitRunner = { arguments, _ in
            if arguments.first == "worktree" {
                throw NSError(domain: "test", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "boom"])
            }
            return ""
        }
        let path = WorktreeService.worktreePath(repoRoot: repo, name: "broken")
        #expect(throws: WorktreeService.WorktreeError.self) {
            try WorktreeService.create(repoRoot: repo, name: "broken", runner: failing)
        }
        #expect(!FileManager.default.fileExists(atPath: path.path))
    }

    @Test("porcelain output parses into worktrees")
    func parsePorcelain() {
        let output = """
        worktree /repo
        HEAD abc123
        branch refs/heads/main

        worktree /repo/.mycoder/worktrees/w1
        HEAD def456
        branch refs/heads/mycoder/w1

        worktree /repo/detached
        HEAD 999999
        detached
        """
        let parsed = WorktreeService.parsePorcelain(output)
        #expect(parsed.count == 3)
        #expect(parsed[0].path == "/repo")
        #expect(parsed[0].branch == "refs/heads/main")
        #expect(parsed[1].branch == "refs/heads/mycoder/w1")
        #expect(parsed[2].branch == nil)
    }
}
