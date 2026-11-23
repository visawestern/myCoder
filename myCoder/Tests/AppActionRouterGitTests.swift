import Foundation
import Testing
@testable import myCoder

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
        AppState(defaults: UserDefaults(suiteName: "action-git-\(UUID().uuidString)")!)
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

    /// Запуск git-команды во временном каталоге; бросает при ненулевом коде.
    @discardableResult
    private func git(_ args: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw GitTestError.commandFailed(args.joined(separator: " "), output)
        }
        return output
    }

    private enum GitTestError: Error, CustomStringConvertible {
        case commandFailed(String, String)
        var description: String { "git failed: \(self)" }
    }

    /// Настоящий репозиторий с одним коммитом и файлом notes.txt.
    private func makeRepo(_ label: String) throws -> (root: URL, bare: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-git-\(label)-\(UUID().uuidString)", isDirectory: true)
        let bare = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-git-bare-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)

        try git(["init", "--initial-branch=main"], in: root)
        try git(["config", "user.email", "tests@mycoder.local"], in: root)
        try git(["config", "user.name", "myCoder Tests"], in: root)
        try "# First\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: root)
        try git(["commit", "-m", "first"], in: root)

        try git(["init", "--bare", "--initial-branch=main"], in: bare)
        try git(["remote", "add", "origin", bare.path], in: root)
        return (root, bare)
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
        let state = makeState()
        let (root, bare) = try makeRepo("chain")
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
        let log = try git(["log", "--oneline"], in: root)
        #expect(log.contains("second"))

        // Push в локальный bare-remote (file://).
        let pushed = try await AppActionRouter.shared.perform(
            action: "git.push", params: [:], appState: state)
        #expect(pushed["pushed"] as? Bool == true)
        // Статус пуша — либо короткое «Pushed successfully», либо вывод git
        // о трекинге remote-ветки.
        let pushMessage = pushed["message"] as? String ?? ""
        #expect(pushMessage == "Pushed successfully" || pushMessage.contains("origin/main"))
        let remoteHead = try git(["rev-parse", "HEAD"], in: bare)
        let localHead = try git(["rev-parse", "HEAD"], in: root)
        #expect(remoteHead.trimmingCharacters(in: .whitespacesAndNewlines)
                == localHead.trimmingCharacters(in: .whitespacesAndNewlines))

        // Ветка + checkout.
        try git(["branch", "feature"], in: root)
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