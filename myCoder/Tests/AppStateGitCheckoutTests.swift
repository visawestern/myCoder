import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// `checkoutGitBranch` работает с настоящим временным git-репозиторием:
/// подменяется только путь: сама команда git выполняется реально.
@MainActor
@Suite("AppState Git — checkout", .serialized)
struct AppStateGitCheckoutTests {

    @Test("checkout: реальная смена ветки и точное сообщение")
    func checkoutRealBranch() async throws {
        let repo = try await GitCheckoutFixture.makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo.path) }
        let state = AppState(defaults: TestDefaults("checkout"))
        state.gitRepositoryPath = repo.path

        await state.checkoutGitBranch(repo.firstBranch)

        #expect(state.gitStatusMessage == "Switched to \(repo.firstBranch)")
        // endGitBusy запланирован через Task — даем ему выполниться.
        await Task.yield()
        await MainActor.run {}
        #expect(!state.isGitBusy)
        let current = try await GitCheckoutFixture.currentBranch(in: repo.path)
        #expect(current == repo.firstBranch)
    }

    @Test("checkout: несуществующая ветка → сообщение об ошибке, без падения")
    func checkoutMissingBranch() async throws {
        let repo = try await GitCheckoutFixture.makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo.path) }
        let state = AppState(defaults: TestDefaults("checkout-missing"))
        state.gitRepositoryPath = repo.path

        await state.checkoutGitBranch("no-such-branch-\(UUID().uuidString)")

        #expect(state.gitStatusMessage?.isEmpty == false)
        await Task.yield()
        await MainActor.run {}
        #expect(!state.isGitBusy)
    }
}

/// Only local fixture Git runs here; all AppState and assertions remain on MainActor.
private enum GitCheckoutFixture {
    private static let worker = DispatchQueue(label: "mycoder.tests.checkout-git.fixture")

    private static func onWorker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            worker.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    static func makeRepo() async throws -> (path: String, firstBranch: String) {
        try await onWorker { try prepareRepo() }
    }

    static func currentBranch(in path: String) async throws -> String {
        try await onWorker { try run(["symbolic-ref", "--short", "HEAD"], in: path) }
    }

    private static func prepareRepo() throws -> (path: String, firstBranch: String) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-checkout-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try run(["init", "-q", "--initial-branch=main"], in: root.path)
            try run(["config", "--local", "user.email", "test@example.com"], in: root.path)
            try run(["config", "--local", "user.name", "Test"], in: root.path)
            // The later application checkout also uses this synthetic repo.
            try run(["config", "--local", "core.hooksPath", "/dev/null"], in: root.path)
            try run(["config", "--local", "protocol.allow", "never"], in: root.path)
            try "seed".write(to: root.appendingPathComponent("seed.txt"), atomically: true, encoding: .utf8)
            try run(["add", "seed.txt"], in: root.path)
            try run(["commit", "-q", "-m", "seed"], in: root.path)
            let first = try run(["symbolic-ref", "--short", "HEAD"], in: root.path)
            try run(["checkout", "-q", "-b", "feature-test"], in: root.path)
            return (root.path, first)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    @discardableResult
    private static func run(_ args: [String], in path: String) throws -> String {
        let directory = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard directory.deletingLastPathComponent().path == temp.path,
              directory.lastPathComponent.hasPrefix("mycoder-checkout-") else {
            throw FixtureError.outsideTemporaryRepo
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.hooksPath=/dev/null"] + args
        process.currentDirectoryURL = directory
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": directory.path, "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ALLOW_PROTOCOL": "", "GIT_TERMINAL_PROMPT": "0", "GIT_TEMPLATE_DIR": "",
        ]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw FixtureError.gitFailed(process.terminationStatus, output)
        }
        return output
    }

    private enum FixtureError: Error {
        case outsideTemporaryRepo
        case gitFailed(Int32, String)
    }
}
