import Foundation
import Testing
import MyCoderTestSupport
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServicesExecution

@Suite("Worker access policy", .serialized)
struct WorkerAccessPolicyTests {

    /// Allocate one exclusive, owner-verified synthetic fixture instead of inheriting the process temp directory.
    /// Test-owned paths and symlinks stay in this scratch tree; shell commands are classified, never executed.
    private func withWorktree<Value>(_ body: (URL, URL) throws -> Value) throws -> Value {
        try SyntheticFixtureDirectory.withDirectory { fixture in
            let root = fixture.root.appendingPathComponent("worktree", isDirectory: true)
            let outside = fixture.root.appendingPathComponent("outside", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: false)
            return try body(root, outside)
        }
    }

    @Test("paths inside the worktree are allowed")
    func inside() throws {
        try withWorktree { root, _ in
            #expect(WorkerAccessPolicy.decide(path: "Sources/A.swift", worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decide(
                path: root.appendingPathComponent("nested/deep/file.txt").path,
                worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decide(path: ".", worktreeRoot: root.path) == .allow)
        }
    }

    @Test("dot-dot escapes and outside paths are denied")
    func outside() throws {
        try withWorktree { root, outside in
            #expect(!WorkerAccessPolicy.decide(
                path: "../main-checkout/App.swift", worktreeRoot: root.path).isAllowed)
            #expect(!WorkerAccessPolicy.decide(
                path: outside.appendingPathComponent("secret.txt").path, worktreeRoot: root.path).isAllowed)
        }
    }

    @Test("a sibling with the same prefix is not inside")
    func prefixSibling() throws {
        try withWorktree { root, _ in
            let sibling = root.path + "-evil"
            #expect(!WorkerAccessPolicy.decide(path: sibling, worktreeRoot: root.path).isAllowed)
        }
    }

    @Test("a symlink cannot lead outside the worktree")
    func symlinkEscape() throws {
        try withWorktree { root, outside in
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("escape"),
                withDestinationURL: outside)

            #expect(!WorkerAccessPolicy.decide(
                path: "escape/secret.txt", worktreeRoot: root.path).isAllowed)
            // A link that stays inside is fine.
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent("inner"), withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(
                at: root.appendingPathComponent("alias"),
                withDestinationURL: root.appendingPathComponent("inner"))
            #expect(WorkerAccessPolicy.decide(
                path: "alias/file.txt", worktreeRoot: root.path) == .allow)
        }
    }

    @Test("no root means no isolation: denied, not silently allowed")
    func emptyRoot() {
        #expect(!WorkerAccessPolicy.decide(path: "a.swift", worktreeRoot: "").isAllowed)
    }

    @Test("shell commands cannot leave the worktree")
    func commandBoundary() throws {
        try withWorktree { root, outside in
            #expect(WorkerAccessPolicy.decideCommand("swift test", worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decideCommand("grep -r foo Sources/", worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decideCommand("cat \(root.path)/a.txt", worktreeRoot: root.path) == .allow)

            #expect(!WorkerAccessPolicy.decideCommand("cat \(outside.path)/secret.txt", worktreeRoot: root.path).isAllowed)
            #expect(!WorkerAccessPolicy.decideCommand("cd .. && ls", worktreeRoot: root.path).isAllowed)
            #expect(!WorkerAccessPolicy.decideCommand("echo $HOME", worktreeRoot: root.path).isAllowed)
            #expect(!WorkerAccessPolicy.decideCommand("cat ~/secret", worktreeRoot: root.path).isAllowed)
        }
    }

    @Test("shell boundary catches bypass spellings (F-WT-1/F-MD-3)")
    func commandBoundaryBypasses() throws {
        try withWorktree { root, outside in
            for command in [
                "echo x>\(outside.path)/secret.txt",
                "cat <\(outside.path)/secret.txt",
                "cat a/../../etc/passwd",
                "ln -s / link",
                "touch \(root.path)/../escape",
                "d=$(dirname \"$PWD\"); touch \"$d/out\"",
                "cp \(outside.path)/secret.txt .",
            ] {
                #expect(!WorkerAccessPolicy.decideCommand(command, worktreeRoot: root.path).isAllowed)
            }

            // Легитимные относительные пути и редиректы внутрь остаются разрешены.
            #expect(WorkerAccessPolicy.decideCommand("cat a.txt > b.txt", worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decideCommand("grep -r foo Sources/", worktreeRoot: root.path) == .allow)
            #expect(WorkerAccessPolicy.decideCommand("swift test", worktreeRoot: root.path) == .allow)
        }
    }
}
