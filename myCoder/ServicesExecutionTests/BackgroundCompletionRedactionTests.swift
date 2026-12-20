import Foundation
import Testing
import MyCoderCore
import MyCoderServicesExecution

@Suite("Background completion output masking")
struct BackgroundCompletionRedactionTests {
    @Test("Model and timeline output mask captured secrets before cropping", arguments: [false, true])
    func completedOutputMasksBeforeCropping(longOutput: Bool) throws {
        let sample = "sample-\(UUID().uuidString)"
        SecretRedactor.register(sample)
        let head = "Начало 📘 "
        let tail = " — итог ✓"
        let edgeWidth = 24
        let logic = BackgroundCommandLogic.self
        let output = longOutput
            ? head + String(repeating: "a", count: logic.resultHeadChars - head.count - edgeWidth)
                + sample + String(repeating: "b", count: logic.maxResultChars)
                + sample + String(repeating: "c", count: logic.maxResultChars - logic.resultHeadChars
                    - tail.count - edgeWidth) + tail
            : head + sample + tail

        var task = BackgroundCommandTask(id: "completion-fixture", command: "fixture", workingDirectory: "")
        task.state = .completed
        task.output = output
        task.outputSettled = true
        task.exitCode = 23

        let modelResult = logic.renderResult(output: task.output, exitCode: 23)
        guard case let .toolCall(name, _, rawResult, callID) = logic.completionPart(for: task) else {
            Issue.record("Expected a background completion card")
            return
        }
        let timelineResult = try #require(rawResult)
        let fragments = [sample, String(sample.prefix(edgeWidth)), String(sample.suffix(edgeWidth))]
        let leaksIntoModel = fragments.contains { modelResult.contains($0) }
        let leaksIntoTimeline = fragments.contains { timelineResult.contains($0) }
        #expect(!leaksIntoModel)
        #expect(!leaksIntoTimeline)
        let sameResult = timelineResult == modelResult
        #expect(sameResult)
        #expect(modelResult.components(separatedBy: "…[masked]").count == (longOutput ? 3 : 2))
        let keepsHead = modelResult.hasPrefix(head)
        let keepsTail = modelResult.hasSuffix(tail + "\n(exit 23)")
        let keepsTruncationNotice = modelResult.contains("output truncated")
        #expect(keepsHead)
        #expect(keepsTail)
        #expect(keepsTruncationNotice == longOutput)
        #expect(modelResult.count < logic.maxResultChars + 300)
        #expect(name == logic.completionToolName)
        #expect(callID == task.id)
        let captureIsUnchanged = task.visibleOutput == output
        #expect(captureIsUnchanged)
        #expect(logic.needsCompletionReport(task, reported: []))
        #expect(!logic.needsCompletionReport(task, reported: [task.id]))
    }

    @Test("Empty and ordinary output keep their previous rendering")
    func ordinaryOutputDoesNotChange() {
        #expect(BackgroundCommandLogic.renderResult(output: "", exitCode: 0) == "(нет вывода)\n(exit 0)")
        #expect(BackgroundCommandLogic.renderResult(output: "готово ✓", exitCode: 0) == "готово ✓\n(exit 0)")
    }

    @Test("Timeline receipt serializes only the display command", arguments: [false, true])
    func completionCommandMasksBeforeSerialization(containsSecret: Bool) throws {
        let sample = "fixture-\(UUID().uuidString)/\"\\\n雪-end"
        SecretRedactor.register(sample)
        let prefix = "команда 📘 "
        let suffix = " — конец"
        let command = prefix + (containsSecret ? sample : #"обычный\путь/«雪»"#) + suffix
        let shown = containsSecret ? prefix + SecretRedactor.mask(sample) + suffix : command
        var task = BackgroundCommandTask(id: "command-receipt", command: command, workingDirectory: "")
        task.output = "готово ✓"
        task.exitCode = 17

        let receipt = BackgroundCommandLogic.completionPart(for: task)
        guard case let .toolCall(name, args, result, callID) = receipt else {
            Issue.record("Expected a background completion card")
            return
        }
        let decoded = try #require(JSONSerialization.jsonObject(with: Data(args.utf8)) as? [String: String])
        #expect(decoded == ["background": "true", "command": shown])
        #expect(!args.contains(String(sample.prefix(32))))
        #expect(name == BackgroundCommandLogic.completionToolName)
        #expect(result == "готово ✓\n(exit 17)")
        #expect(callID == task.id)
        #expect(task.command == command)
    }
}
