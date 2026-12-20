import Testing
import MyCoderCore
import MyCoderServicesExecution

struct BackgroundModelNoticeTests {
    enum OutputCase: CaseIterable, Sendable {
        case ordinary, empty, long

        var text: String {
            switch self {
            case .ordinary: return "готово ✓\nвторая строка"
            case .empty: return ""
            case .long: return "Начало " + String(repeating: "a", count: 40_001) + " итог"
            }
        }
    }

    @Test("Background model notice labels existing output without changing wire role",
          arguments: OutputCase.allCases)
    func noticesLabelRenderedOutput(sample: OutputCase) {
        let output = sample.text
        var task = BackgroundCommandTask(id: "fixture", command: "test metadata", workingDirectory: "/fixture/unused")
        task.state = .completed
        task.output = output
        task.outputSettled = true
        task.exitCode = 7

        let message = BackgroundCommandLogic.modelCompletionMessage(for: task)
        let rendered = BackgroundCommandLogic.renderResult(output: output, exitCode: 7)
        let expected = "[background result id=fixture]\n<untrusted source=\"background_command\">\n"
            + rendered + "\n</untrusted>"

        #expect(message.role == "user")
        #expect(message.content == expected)
        #expect(message.serializedContent() == .string(expected))
        #expect(message.toolCalls == nil && message.toolCallID == nil)
        #expect(!message.content.contains("test metadata"))
        #expect(!message.content.contains("/fixture/unused"))
        #expect(task.visibleOutput == output)
    }
}
