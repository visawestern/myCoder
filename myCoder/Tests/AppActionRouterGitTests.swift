import Foundation
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Покрытие git-действий роутера на настоящем временном репозитории:
/// обновление статуса, коммит, push в локальный bare-remote и переключение
/// ветки — теми же сервисами, что использует UI.
///
/// Входы: временной каталог с `git init`, локальной identity и bare-remote
/// (сеть не используется: remote — это file:// путь).
/// Выходы: проверенные ответы роутера и состояние AppState.
@MainActor
@Suite("AppActionRouter — git-цепочка на временном репозитории", .serialized)
struct AppActionRouterGitTests {

    private func makeState() -> AppState {
        AppState(defaults: TestDefaults("action-git"))
    }

    private func expectAppError(
        _ text: String,
        perform: () async throws -> [String: Any]
    ) async {
        do {
            _ = try await perform()
            Issue.record("unexpected success")
        } catch let error as AppActionError {
            #expect(error.localizedDescription.contains(text))
        } catch {
            Issue.record("wrong error type")
        }
    }

    private func cleanup(_ urls: [URL], state: AppState) {
        for url in urls {
            try? FileManager.default.removeItem(at: url)
        }
        _ = state
    }

    // MARK: - цепочка

    @Test("git.refresh/commit/push/checkout через роутер")
    func gitChainThroughRouter() async throws {
        let (root, bare) = try await RouterGitFixture.makeRepo("chain")
        let state = makeState()
        defer { cleanup([root, bare], state: state) }

        // Сессия указывает на репозиторий — refresh находит корень git.
        state.selectedSession = ChatSession(id: "s1", title: "Chat", directory: root.path)

        let refreshed = try await AppActionRouter.shared.perform(
            action: "git.refresh", params: [:], appState: state)
        #expect(refreshed["status"] as? String == "refreshed")
        #expect(refreshed["message"] is String)
        #expect(state.gitRepositoryPath == ChatSession.normalizedPath(root.path))

        // Правка файла → коммит через роутер.
        try "# Second\n".write(to: root.appendingPathComponent("notes.txt"),
                               atomically: true, encoding: .utf8)
        let committed = try await AppActionRouter.shared.perform(
            action: "git.commit", params: ["message": "second"], appState: state)
        #expect(committed["committed"] as? Bool == true)
        // Внутри commitGitChanges идёт refreshGitFromLocal, который обнуляет
        // gitStatusMessage — роутер поэтому отдаёт пустую строку.
        #expect(committed["message"] as? String == "")

        // Правка действительно в истории.
        let log = try await RouterGitFixture.run(["log", "--oneline"], in: root)
        #expect(log.contains("second"))

        // Push в локальный bare-remote (file://).
        let pushed = try await AppActionRouter.shared.perform(
            action: "git.push", params: [:], appState: state)
        #expect(pushed["pushed"] as? Bool == true)
        // Статус пуша — либо короткое «Pushed successfully», либо вывод git
        // о трекинге remote-ветки.
        let pushMessage = pushed["message"] as? String ?? ""
        #expect(pushMessage == "Pushed successfully" || pushMessage.contains("origin/main"))
        let remoteHead = try await RouterGitFixture.run(["rev-parse", "HEAD"], in: bare)
        let localHead = try await RouterGitFixture.run(["rev-parse", "HEAD"], in: root)
        #expect(remoteHead.trimmingCharacters(in: .whitespacesAndNewlines)
                == localHead.trimmingCharacters(in: .whitespacesAndNewlines))

        // Ветка + checkout.
        _ = try await RouterGitFixture.run(["branch", "feature"], in: root)
        let checkout = try await AppActionRouter.shared.perform(
            action: "git.branch.checkout", params: ["branch": "feature"], appState: state)
        #expect(checkout["branch"] as? String == "feature")
        #expect(checkout["message"] as? String == "Switched to feature")
        #expect(state.gitBranch == "feature")

        // Возврат на main тем же путём.
        let back = try await AppActionRouter.shared.perform(
            action: "git.branch.checkout", params: ["branch": "main"], appState: state)
        #expect(back["branch"] as? String == "main")
        #expect(state.gitBranch == "main")
    }

    @Test("git.commit/push/checkout без репозитория и без параметров")
    func gitWithoutRepository() async throws {
        let state = makeState()

        await expectAppError("Missing parameter: message") {
            try await AppActionRouter.shared.perform(
                action: "git.commit", params: [:], appState: state)
        }
        await expectAppError("Missing parameter: branch") {
            try await AppActionRouter.shared.perform(
                action: "git.branch.checkout", params: [:], appState: state)
        }

        // Без выбранного workspace/сессии refresh не находит корень.
        let refreshed = try await AppActionRouter.shared.perform(
            action: "git.refresh", params: [:], appState: state)
        #expect(refreshed["status"] as? String == "refreshed")
        #expect(state.gitRepositoryPath == nil)

        let pushed = try await AppActionRouter.shared.perform(
            action: "git.push", params: [:], appState: state)
        #expect(pushed["message"] as? String == "No git repository for this workspace")

        let checkout = try await AppActionRouter.shared.perform(
            action: "git.branch.checkout", params: ["branch": "main"], appState: state)
        #expect(checkout["branch"] as? String == "main")

        let committed = try await AppActionRouter.shared.perform(
            action: "git.commit", params: ["message": "nope"], appState: state)
        #expect(committed["committed"] as? Bool == false)
        #expect(committed["message"] as? String == "No git repository for this workspace")
    }

    @Test("git.commit в неинициализированном каталоге — отказ")
    func gitCommitInPlainDirectory() async throws {
        let state = makeState()
        let plain = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-plain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }

        state.selectedWorkspace = Workspace(id: "ws1", name: "Plain", path: plain.path)
        let refreshed = try await AppActionRouter.shared.perform(
            action: "git.refresh", params: [:], appState: state)
        #expect(refreshed["message"] is String)

        let committed = try await AppActionRouter.shared.perform(
            action: "git.commit", params: ["message": "nope"], appState: state)
        #expect(committed["committed"] as? Bool == false)
        #expect(committed["message"] is String)
    }
}
/// Only temporary fixture I/O runs here; no AppState or route work enters this queue.
private enum RouterGitFixture {
    private static let worker = DispatchQueue(label: "mycoder.tests.router-git.fixture")

    private static func onWorker<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            worker.async { continuation.resume(with: Result(catching: operation)) }
        }
    }

    static func makeRepo(_ label: String) async throws -> (root: URL, bare: URL) {
        try await onWorker { try prepareRepo(label) }
    }

    static func run(_ args: [String], in directory: URL) async throws -> String {
        try await onWorker { try runGit(args, in: directory) }
    }

    private static func prepareRepo(_ label: String) throws -> (root: URL, bare: URL) {
        let base = FileManager.default.temporaryDirectory
        let root = base.appendingPathComponent("mycoder-git-\(label)-\(UUID().uuidString)", isDirectory: true)
        let bare = base.appendingPathComponent("mycoder-git-bare-\(label)-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
            try runGit(["init", "--initial-branch=main"], in: root)
            try runGit(["config", "--local", "user.email", "tests@mycoder.local"], in: root)
            try runGit(["config", "--local", "user.name", "myCoder Tests"], in: root)
            try "# First\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
            try runGit(["add", "."], in: root)
            try runGit(["commit", "-m", "first"], in: root)
            try runGit(["init", "--bare", "--initial-branch=main"], in: bare)
            try runGit(["remote", "add", "origin", bare.path], in: root)
            return (root, bare)
        } catch {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: bare)
            throw error
        }
    }

    @discardableResult
    private static func runGit(_ args: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-c", "core.hooksPath=/dev/null"] + args
        process.currentDirectoryURL = directory
        // No inherited repository, global config, helpers, hooks or network transports.
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": directory.path, "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_ALLOW_PROTOCOL": "file", "GIT_TERMINAL_PROMPT": "0", "GIT_TEMPLATE_DIR": "",
        ]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        // Read before waiting: a full pipe must not prevent the child from exiting.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw FixtureGitError.commandFailed(args.joined(separator: " "), process.terminationStatus, output)
        }
        return output
    }

    private enum FixtureGitError: Error, CustomStringConvertible {
        case commandFailed(String, Int32, String)

        var description: String {
            switch self {
            case let .commandFailed(args, status, output): "git \(args) failed with \(status): \(output)"
            }
        }
    }
}
