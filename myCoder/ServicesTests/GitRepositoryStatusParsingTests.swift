import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Real-git coverage for `GitRepository` porcelain/numstat parsing. No fakes:
/// a throwaway repository under /tmp exercises the actual parser paths.
@Suite("GitRepository — разбор статуса и numstat", .serialized)
struct GitRepositoryStatusParsingTests {

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mimo-git-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func runGit(_ args: [String], in root: URL) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = root
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do { try p.run() } catch { return -1 }
        p.waitUntilExit()
        return p.terminationStatus
    }

    @Test("modified, deleted, renamed, added — статусы и счётчики")
    func allPorcelainStatuses() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(runGit(["init", "-q"], in: root) == 0)
        _ = runGit(["config", "user.email", "test@example.com"], in: root)
        _ = runGit(["config", "user.name", "tester"], in: root)

        for name in ["a.txt", "b.txt", "c.txt", "d.txt"] {
            try "base\n".write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // Binary file produces "-" / "-" in numstat.
        try Data([0x00, 0x01, 0x02]).write(to: root.appendingPathComponent("bin.dat"))
        #expect(runGit(["add", "-A"], in: root) == 0)
        #expect(runGit(["commit", "-qm", "base"], in: root) == 0)

        try "changed\n".write(to: root.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: root.appendingPathComponent("b.txt"))
        #expect(runGit(["mv", "c.txt", "c2.txt"], in: root) == 0)
        try "new\n".write(to: root.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try Data([0x00, 0x01, 0x02, 0x03]).write(to: root.appendingPathComponent("bin.dat"))

        let changes = try GitRepository.workingTreeChanges(in: root.path)
        let byPath = Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0) })
        #expect(byPath["a.txt"]?.status == "modified")
        #expect(byPath["a.txt"]?.additions == 1)
        #expect(byPath["b.txt"]?.status == "deleted")
        #expect(byPath["c2.txt"]?.status == "renamed")
        #expect(byPath["new.txt"]?.status == "added")
        #expect(byPath["new.txt"]?.additions == 1)
        #expect(byPath["bin.dat"] != nil)
        #expect(changes.map(\.path) == changes.map(\.path).sorted())
    }

    @Test("пустой путь и не-репозиторий дают честные ошибки")
    func errorPaths() throws {
        #expect(throws: GitCommandError.notARepository) {
            try GitRepository.repositoryRoot(for: "  ")
        }
        #expect(GitRepository.currentBranch(in: "/tmp") == "main")
        #expect(throws: GitCommandError.emptyCommitMessage) {
            try GitRepository.commitAll(in: "/tmp", message: "  ")
        }
        do {
            _ = try GitRepository.commitAll(in: "/tmp", message: "message")
            Issue.record("commit outside a repository must fail")
        } catch GitCommandError.commandFailed(let message) {
            #expect(message.isEmpty == false)
        }
    }
}
