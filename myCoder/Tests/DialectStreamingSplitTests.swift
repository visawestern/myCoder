import Testing
import Foundation
@testable import myCoder

/// Фаза 2.2: стриминг-разрезы. Для короткой фикстуры каждого диалекта режем
/// текст на КАЖДОЙ границе символа и проверяем префикс полным конвейером:
/// ни краша, ни «полного» вызова с обрезанными аргументами без пометки
/// truncated — такой вызов исполнился бы с неверными данными.
@Suite("Dialects — streaming split на каждой границе")
struct DialectStreamingSplitTests {

    private struct Fixture {
        let dialect: String
        let text: String
    }

    private var fixtures: [Fixture] {
        [
            Fixture(dialect: "fence", text: "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a.md\"}}\n```"),
            Fixture(dialect: "hermes-pro", text: "<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}</tool_call>"),
            Fixture(dialect: "kimi", text: "<|tool_call_begin|>functions.read_file:0<|tool_call_argument_begin|>{\"path\": \"a.md\"}<|tool_call_end|>"),
            Fixture(dialect: "cohere", text: "<|START_ACTION|>[{\"tool_name\": \"read_file\", \"parameters\": {\"path\": \"a.md\"}}]<|END_ACTION|>"),
            Fixture(dialect: "phi", text: "functools[{\"name\": \"read_file\", \"parameters\": {\"path\": \"a.md\"}}]"),
            Fixture(dialect: "dsml", text: "<｜DSML｜ invoke name=\"read_file\"><｜DSML｜ parameter name=\"path\" string=\"true\">a.md</｜DSML｜ parameter></｜DSML｜ invoke>"),
            Fixture(dialect: "glm-function", text: "<tool_call><function=read_file><parameter=path>a.md</parameter></function></tool_call>"),
            Fixture(dialect: "mistral", text: "[TOOL_CALLS][{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}]"),
            Fixture(dialect: "python_tag", text: "<|python_tag|>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}"),
            Fixture(dialect: "gemma", text: "<start_function_call>call:read_file{path:<|\"|>a.md<|\"|>}<end_function_call>"),
            Fixture(dialect: "anthropic-invoke", text: "<invoke name=\"read_file\"><parameter name=\"path\">a.md</parameter></invoke>"),
            Fixture(dialect: "minimax", text: "<minimax:tool_call><invoke name=\"read_file\"><parameter name=\"path\">a.md</parameter></invoke></minimax:tool_call>"),
            Fixture(dialect: "hunyuan-a13b", text: "<tool_calls>[{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}]</tool_calls>"),
        ]
    }

    @Test("полная фикстура каждого диалекта даёт ровно один ожидаемый вызов")
    func fullFixturesParse() {
        for fixture in fixtures {
            let calls = WebToolProtocolEmulator.parseToolCalls(from: fixture.text)
            let reads = calls.filter {
                WebToolProtocolEmulator.canonicalized($0).name == "read_file"
            }
            #expect(reads.count == 1, "\(fixture.dialect): ожидался 1 read_file, получено \(calls.map(\.name))")
            #expect(reads.first?.arguments["path"] == "a.md",
                    "\(fixture.dialect): аргумент path = \(reads.first?.arguments["path"] ?? "nil")")
        }
    }

    @Test("разрез на каждой границе: нет ложных полных вызовов и взрывов количества")
    func everyCutIsSafe() {
        for fixture in fixtures {
            let chars = Array(fixture.text)
            for cut in 0...chars.count {
                let prefix = String(chars.prefix(cut))
                let calls = WebToolProtocolEmulator.parseToolCalls(from: prefix)
                #expect(calls.count <= 2,
                        "\(fixture.dialect) cut=\(cut): \(calls.count) вызовов из префикса")
                for call in calls {
                    let canonical = WebToolProtocolEmulator.canonicalized(call).name
                    let truncated = call.arguments["__mycoder_truncated"] == "1"
                    if canonical == "read_file" && !truncated {
                        #expect(call.arguments["path"] == "a.md",
                                "\(fixture.dialect) cut=\(cut): полный вызов с обрезанным path=\(call.arguments["path"] ?? "nil")")
                    }
                }
            }
        }
    }
}
