import Foundation
import Testing
import MyCoderCore
import MyCoderServicesExecution

@Suite("Background terminal display masking")
struct BackgroundTerminalDisplayRedactionTests {
    @Test("Task title and expanded text mask a registered fixture without changing the command")
    func titleUsesMaskedTextBeforeShortening() {
        let fixture = "fixture-command-display-marker-2026"
        SecretRedactor.register(fixture)
        let raw = "routine build " + fixture + "\nsecond fixture line"
        let task = BackgroundCommandTask(command: raw, workingDirectory: "")
        let mask = SecretRedactor.mask(fixture)

        #expect(task.command == raw)
        #expect(task.displayCommand == "routine build " + mask + "\nsecond fixture line")
        #expect(task.displayTitle == "routine build " + mask)
        let context = BackgroundCommandLogic.runningTerminalsSection(tasks: [task], now: task.createdAt)
        #expect(context?.contains("routine build " + mask + " second fixture line") == true)
        #expect(context?.contains(fixture) == false)
    }

    @Test("Running and completed terminal output use sanitized snapshots", arguments: [false, true])
    func terminalDisplayUsesMaskedOutput(completed: Bool) {
        let fixture = "fixture-captured-output-marker-2026"
        SecretRedactor.register(fixture)
        let raw = "Данные: " + fixture + "\nГотово ✓"
        var task = BackgroundCommandTask(command: "fixture", workingDirectory: "")
        if completed {
            task.output = raw
            task.state = .completed
            task.exitCode = 0
        } else {
            task.liveOutput = raw
        }

        #expect(task.visibleOutput == raw)
        #expect(task.displayOutput == "Данные: " + SecretRedactor.mask(fixture) + "\nГотово ✓")
    }

    @Test("Ordinary and empty display output keep their text")
    func displayDoesNotChangeOrdinaryOutput() {
        var task = BackgroundCommandTask(command: "check fixture", workingDirectory: "")
        #expect(task.displayTitle == "check fixture")
        #expect(task.displayOutput.isEmpty)
        task.liveOutput = "Готово ✓"
        #expect(task.displayOutput == "Готово ✓")
    }
}
