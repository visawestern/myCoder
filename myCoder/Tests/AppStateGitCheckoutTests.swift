import Foundation
import Testing
@testable import myCoder

/// `checkoutGitBranch` работает с настоящим временным git-репозиторием:
/// подменяется только путь: сама команда git выполняется реально.
@MainActor
@Suite("AppState Git — checkout", .serialized)
struct AppStateGitCheckoutTests {

    private func run(_ args: [String], in dir: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func makeRepo() throws -> (path: String, firstBranch: String) {
        let path = NSTemporaryDirectory() + "mycoder-checkout-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = try run(["init", "-q"], in: path)
        _ = try run(["config", "user.email", "test@example.com"], in: path)
        _ = try run(["config", "user.name", "Test"], in: path)
        try "seed".write(toFile: path + "/seed.txt", atomically: true, encoding: .utf8)
        _ = try run(["add", "seed.txt"], in: path)
        _ = try run(["commit", "-q", "-m", "seed"], in: path)
        let first = try run(["symbolic-ref", "--short", "HEAD"], in: path)
        _ = try run(["checkout", "-q", "-b", "feature-test"], in: path)
        return (path, first)
    }

    @Test("checkout: реальная смена ветки и точное сообщение")
    func checkoutRealBranch() async throws {
        let repo = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo.path) }
        let state = AppState(defaults: UserDefaults(suiteName: "checkout-\(UUID().uuidString)")!)
        state.gitRepositoryPath = repo.path

        await state.checkoutGitBranch(repo.firstBranch)

        #expect(state.gitStatusMessage == "Switched to \(repo.firstBranch)")
        // endGitBusy запланирован через Task — даем ему выполниться.
        await Task.yield()
        await MainActor.run {}
        #expect(!state.isGitBusy)
        let current = try run(["symbolic-ref", "--short", "HEAD"], in: repo.path)
        #expect(current == repo.firstBranch)
    }

    @Test("checkout: несуществующая ветка → сообщение об ошибке, без падения")
    func checkoutMissingBranch() async throws {
        let repo = try makeRepo()
        defer { try? FileManager.default.removeItem(atPath: repo.path) }
        let state = AppState(defaults: UserDefaults(suiteName: "checkout-missing-\(UUID().uuidString)")!)
        state.gitRepositoryPath = repo.path

        await state.checkoutGitBranch("no-such-branch-\(UUID().uuidString)")

        #expect(state.gitStatusMessage?.isEmpty == false)
        await Task.yield()
        await MainActor.run {}
        #expect(!state.isGitBusy)
    }
}
