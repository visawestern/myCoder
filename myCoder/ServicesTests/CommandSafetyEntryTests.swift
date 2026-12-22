import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderServices

@MainActor
@Suite("Жёсткий запрет до исполнения команды")
struct CommandSafetyEntryTests {
    private let deniedReason = "System reboot/shutdown is blocked (destructive command)."

    private func scratch() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("command-refusal-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    // Only an intentionally absent file within the disposable cwd: never
    // call a system binary, install a script, or resolve this name via PATH.
    private let missingFixture = "./shutdown"

    @Test("Оба входа run_command отказывают до регистрации фоновой задачи",
          arguments: [false, true])
    func toolRejectsBeforeRegisteringTask(runsInBackground: Bool) async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try #require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(missingFixture).path))
        let session = "command-refusal-fixture"
        let executor = ProjectWebToolExecutor(projectRoot: root.path, sessionId: session, accessLevel: .fullAccess,
                                               homeDirectory: root)
        let output: String
        if runsInBackground {
            output = await executor.startBackgroundCommand(missingFixture, workingDirectory: root.path)
        } else {
            output = await executor.runCommandInBackground(missingFixture, workingDirectory: root.path)
        }
        #expect(output == "error: \(deniedReason)\n(exit 2)")
        let registered = await executor.services.backgroundCommands.snapshot()
        #expect(registered.isEmpty, "проверка должна остановить вызов до создания задачи")
    }

    @Test("Фоновый центр сам сохраняет жёсткий отказ, даже без входа через инструмент")
    func terminalRejectsDirectStart() async throws {
        let root = try scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        try #require(!FileManager.default.fileExists(atPath: root.appendingPathComponent(missingFixture).path))
        let center = BackgroundCommandCenter()
        let id = await center.start(command: missingFixture, workingDirectory: root.path,
                                    sessionID: "terminal-refusal-fixture", timeoutSeconds: 2)
        let refusal = try #require(await center.task(id: id))
        #expect(refusal.state == .completed)
        #expect(refusal.exitCode == 2)
        #expect(refusal.output == "error: \(deniedReason)")
        #expect(await center.activeTasks().isEmpty)
        #expect(refusal.outputSettled)
        let ready = await center.awaitCompletion(id: id, timeoutSeconds: 0)
        #expect(ready == refusal, "отказ не должен заставлять ожидать вывод несуществующего процесса")
    }
}
