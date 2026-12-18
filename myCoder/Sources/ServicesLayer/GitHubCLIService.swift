import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Thread-safe accumulator for a subprocess's streamed output. `readabilityHandler`
/// callbacks arrive on a background queue, so the buffer and the "one-time code
/// already reported" flag live together in one `Mutex` (книга, п. 4.2):
/// дописывание и проверка кода — одна атомарная операция.
package final class OutputAccumulator: Sendable {
    private struct State: Sendable {
        var buffer = ""
        var codeReported = false
    }

    private let state = Mutex(State())

    /// Appends a chunk and returns the one-time code exactly once, the first
    /// time it appears in the accumulated output.
    /// - Input: очередной кусок вывода.
    /// - Output: одноразовый код при первом появлении, иначе nil.
    /// - What: дописывание и проверка флага внутри одного `withLock`.
    /// - Dependencies: `GitPublishFlowLogic.oneTimeCode`, `Mutex`.
    package func append(_ chunk: String) -> String? {
        state.withLock { state in
            state.buffer += chunk
            guard !state.codeReported, let code = GitPublishFlowLogic.oneTimeCode(from: state.buffer) else {
                return nil
            }
            state.codeReported = true
            return code
        }
    }

    /// - Input: нет.
    /// - Output: весь накопленный вывод.
    /// - What: снимок буфера под замком.
    /// - Dependencies: `Mutex`.
    package var text: String {
        state.withLock { $0.buffer }
    }
}

package enum GitHubCLIError: LocalizedError {
    case brewNotFound
    case commandFailed(String)

    package var errorDescription: String? {
        switch self {
        case .brewNotFound:
            return "Homebrew is not installed. Install GitHub CLI manually from cli.github.com."
        case .commandFailed(let output):
            return output
        }
    }
}

/// Runs GitHub CLI (`gh`) and Homebrew commands for the publish wizard.
package enum GitHubCLIService {

    /// - Input: путь к gh и опциональный runner.
    /// - Output: статус CLI и найденный путь.
    /// - What: проверяет установку и авторизацию через `gh auth status`.
    /// - Dependencies: `GitPublishFlowLogic`, `CommandRunner`, `runForExitCode`.
    package static func detect(
        ghExecutablePath: @escaping () -> String? = { GitPublishFlowLogic.ghExecutablePath() },
        runner: CommandRunner? = nil
    ) async -> (status: GitHubCLIStatus, ghPath: String?) {
        guard let ghPath = ghExecutablePath() else {
            return (.notInstalled, nil)
        }
        let exitCode: Int32?
        if let runner {
            exitCode = (await runner(ghPath, ["auth", "status"], nil, nil, 60)).exitCode
        } else {
            exitCode = await runForExitCode(executable: ghPath, arguments: ["auth", "status"])
        }
        return (GitPublishFlowLogic.status(ghInstalled: true, authStatusExitCode: exitCode), ghPath)
    }

    /// - Input: путь к brew и опциональный runner.
    /// - Output: нет; бросает brewNotFound или commandFailed.
    /// - What: ставит gh через Homebrew с таймаутом 600 с.
    /// - Dependencies: `GitPublishFlowLogic`, `CommandRunner`, `run`, `GitHubCLIError`.
    package static func installViaHomebrew(
        brewExecutablePath: @escaping () -> String? = { GitPublishFlowLogic.brewExecutablePath() },
        runner: CommandRunner? = nil
    ) async throws {
        guard let brewPath = brewExecutablePath() else {
            throw GitHubCLIError.brewNotFound
        }
        let result: CommandResult
        if let runner {
            result = await runner(brewPath, ["install", "gh"], nil, nil, 600)
        } else {
            result = await run(executable: brewPath, arguments: ["install", "gh"], timeout: 600)
        }
        guard result.exitCode == 0 else {
            throw GitHubCLIError.commandFailed(result.output)
        }
    }

    /// Runs `gh auth login --web`. The one-time device code from the CLI
    /// output is reported through `onCode` so the UI can show it while the
    /// browser flow is in progress.
    /// - Input: `ghPath` — String, `onCode` — @escaping @MainActor (String) -> Void
    /// - Output: нет
    /// - What: Runs `gh auth login --web`. The one-time device code from the CLI browser flow is in progress.
    /// - Dependencies: `Process`, `GitPublishFlowLogic.loginArguments`, `Pipe`, `OutputAccumulator`, `CheckedContinuation`, `GitHubCLIError.commandFailed`
    package static func signIn(ghPath: String, onCode: @escaping @MainActor (String) -> Void) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ghPath)
        process.arguments = GitPublishFlowLogic.loginArguments

        let outputPipe = Pipe()
        process.standardOutput = outputPipe
        process.standardError = outputPipe

        // `gh auth login --web` waits for Enter before opening the browser.
        let stdinPipe = Pipe()
        process.standardInput = stdinPipe

        // The readabilityHandler fires on a background thread, so its mutable
        // state must live behind a thread-safe reference (not captured `var`s,
        // which are a data race under the Swift 6 language mode).
        let accumulator = OutputAccumulator()
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            if let code = accumulator.append(chunk) {
                Task { @MainActor in onCode(code) }
            }
        }

        try process.run()
        stdinPipe.fileHandleForWriting.write(Data("\n".utf8))
        stdinPipe.fileHandleForWriting.closeFile()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            process.terminationHandler = { _ in continuation.resume() }
        }
        outputPipe.fileHandleForReading.readabilityHandler = nil

        guard process.terminationStatus == 0 else {
            throw GitHubCLIError.commandFailed(accumulator.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// - Input: gh, имя, видимость, workspace, runner.
    /// - Output: текст результата создания репозитория.
    /// - What: вызывает `gh repo create` с source/remote/push в workspace.
    /// - Dependencies: `CommandRunner`, `GitPublishFlowLogic.createRepoArguments`.
    package static func createRepository(
        ghPath: String,
        repoName: String,
        isPublic: Bool,
        workspacePath: String,
        runner: CommandRunner? = nil
    ) async throws -> String {
        let result = await (runner ?? run)(
            ghPath,
            GitPublishFlowLogic.createRepoArguments(repoName: repoName, isPublic: isPublic),
            workspacePath, nil, 300
        )
        guard result.exitCode == 0 else {
            throw GitHubCLIError.commandFailed(result.output)
        }
        return result.output
    }

    /// Runs `gh pr create` for the current branch (Раздел 5 п.16 — `/pr` must
    /// create a real pull request, not just send text to the model).
    /// - Input: `ghPath` — String, `title` — String, `body` — String, `workspacePath` — String, `runner` — CommandRunner?
    /// - Output: String
    /// - What: Runs `gh pr create` for the current branch (Раздел 5 п.16 — `/pr` must create a real pull request, not just send text to the model).
    /// - Dependencies: `CommandRunner`, `GitHubCLIError.commandFailed`
    package static func createPullRequest(
        ghPath: String,
        title: String,
        body: String,
        workspacePath: String,
        runner: CommandRunner? = nil
    ) async throws -> String {
        var arguments = ["pr", "create", "--title", title]
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            arguments += ["--body", trimmedBody]
        }
        let result = await (runner ?? run)(
            ghPath, arguments, workspacePath, nil, 300
        )
        guard result.exitCode == 0 else {
            throw GitHubCLIError.commandFailed(result.output)
        }
        return result.output
    }

    // MARK: - Process helpers

    /// Результат одной CLI-команды. Внутренний тип, чтобы тесты могли
    /// подставить скриптованный runner через DI-шов (без реального Process).
    package struct CommandResult {
        package let exitCode: Int32
        package let output: String

        package init(exitCode: Int32, output: String) {
            self.exitCode = exitCode
            self.output = output
        }
    }

    /// DI-шовrunner: `(executable, arguments, currentDirectory, stdin, timeout)`.
    /// Прод использует реальный `run` (дефолт) — поведение не меняется.
    package typealias CommandRunner = @Sendable (
        String, [String], String?, String?, TimeInterval
    ) async -> CommandResult

    /// - Input: исполняемый файл и аргументы.
    /// - Output: код выхода или nil.
    /// - What: запускает `run` и берёт exitCode.
    /// - Dependencies: `run`.
    private static func runForExitCode(executable: String, arguments: [String]) async -> Int32? {
        let result = await run(executable: executable, arguments: arguments)
        return result.exitCode
    }

    /// - Input: executable, аргументы, каталог, stdin, таймаут.
    /// - Output: результат команды.
    /// - What: асинхронно запускает процесс и собирает вывод.
    /// - Dependencies: `CommandResult`, `BoundedProcessRunner`.
    private static func run(
        executable: String,
        arguments: [String],
        currentDirectory: String? = nil,
        stdin: String? = nil,
        timeout: TimeInterval = 60
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: runBlocking(
                    executable: executable,
                    arguments: arguments,
                    currentDirectory: currentDirectory,
                    stdin: stdin,
                    timeout: timeout
                ))
            }
        }
    }

    /// - Input: executable, аргументы, каталог, stdin, таймаут.
    /// - Output: результат команды.
    /// - What: синхронно запускает процесс и собирает вывод.
    /// - Dependencies: `CommandResult`, `Process`.
    private static func runBlocking(
        executable: String,
        arguments: [String],
        currentDirectory: String?,
        stdin: String?,
        timeout: TimeInterval
    ) -> CommandResult {
        let r = BoundedProcessRunner.run(executable: executable,
                                         arguments: arguments,
                                         workingDirectory: currentDirectory,
                                         timeout: timeout,
                                         standardInputText: stdin)
        if let e = r.launchError { return CommandResult(exitCode: -1, output: e) }
        if r.timedOut {
            return CommandResult(exitCode: -1,
                                 output: "Command timed out: \(executable) \(arguments.joined(separator: " "))")
        }
        return CommandResult(exitCode: r.exitCode,
                             output: r.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
