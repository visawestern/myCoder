import Testing
import Foundation
@testable import MyCoderCore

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
            Fixture(dialect: "hermes-name-args", text: "<tool_call><name>read_file</name><args>{\"path\": \"a.md\"}</args></tool_call>"),
            Fixture(dialect: "anthropic-tool-use", text: "<tool_use name=\"read_file\"><input>{\"path\": \"a.md\"}</input></tool_use>"),
            Fixture(dialect: "function-call-tag", text: "<function_call name=\"read_file\" arguments='{\"path\": \"a.md\"}'></function_call>"),
            Fixture(dialect: "ernie", text: "<ernie:tool_call>{\"name\": \"read_file\", \"args\": {\"path\": \"a.md\"}}</ernie:tool_call>"),
            Fixture(dialect: "attribute-tool-call", text: "<tool_call name=\"read_file\">{\"path\": \"a.md\"}</tool_call>"),
            Fixture(dialect: "deepseek-special", text: "<｜tool▁call▁begin｜>function<｜tool▁sep｜>read_file{\"path\": \"a.md\"}<｜tool▁call▁end｜>"),
            Fixture(dialect: "tagged-arg-key", text: "<tool_call>read_file<arg_key>path</arg_key><arg_value>a.md</arg_value></tool_call>"),
            Fixture(dialect: "short-tagged", text: "<read_file>path=a.md</read_file>"),
            Fixture(dialect: "informal", text: "[tool call: read_file path \"a.md\"]"),
            Fixture(dialect: "bare-json", text: "{\"name\": \"read_file\", \"args\": {\"path\": \"a.md\"}}"),
            Fixture(dialect: "glm-unwrapped", text: "<function=read_file><parameter=path>a.md</parameter></function>"),
            Fixture(dialect: "hermes-name-args-bare", text: "<name>read_file</name><args>{\"path\": \"a.md\"}</args>"),
            Fixture(dialect: "attribute-newline", text: "<tool_call\nname=\"read_file\">{\"path\": \"a.md\"}</tool_call>"),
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

    /// Кросс-инвариант конвейера: если диалект РАСПОЗНАН как вызов, его сырой
    /// блок не имеет права остаться в видимом тексте пузыря (класс дефекта
    /// 2026-11-09: DSML исполнялся, но оставался в ответе). Фикстуры
    /// бессюжетные, поэтому после чистки не должно остаться ни имени, ни
    /// аргумента.
    @Test("распознанный диалект не протекает в видимый текст")
    func parsedDialectsAreStripped() {
        for fixture in fixtures {
            let visible = ToolProtocolStripping.visibleText(from: fixture.text)
            // Фикстура целиком состоит из вызова: в пузыре не должно
            // остаться НИЧЕГО — ни маркеров, ни обёрток, ни аргументов.
            #expect(visible.isEmpty,
                    "\(fixture.dialect): в видимом тексте остаток: \(visible)")
        }
    }

    @Test("вложенные аргументы из двух парсеров не дублируются")
    func nestedArgumentsDedupe() {
        // Hunyuan-массив одновременно видят marker-парсер и Hermes-Pro.
        // Вложенный объект должен нормализоваться одинаково, иначе дедуп не
        // схлопнет вызов и он исполнится дважды.
        let text = "<tool_calls>[{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\", \"opts\": {\"z\": 1, \"a\": [true, null]}}}]</tool_calls>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1,
                "дубликаты: \(calls.map { "\($0.name) \($0.arguments)" })")
    }

    @Test("один вызов из fence и из диалекта не дублируется")
    func fenceAndDialectDedupe() {
        let text = "```tool\n{\"name\": \"read_file\", \"args\": {\"path\": \"a.md\"}}\n```\n<tool_call>{\"name\": \"read_file\", \"arguments\": {\"path\": \"a.md\"}}</tool_call>"
        let calls = WebToolProtocolEmulator.parseToolCalls(from: text)
        #expect(calls.count == 1,
                "дубликаты: \(calls.map { "\($0.name) \($0.arguments)" })")
    }

    @Test("разрез на каждой границе: полный вызов не остаётся в видимом тексте")
    func everyCutWithCompleteCallIsStripped() {
        for fixture in fixtures {
            let chars = Array(fixture.text)
            for cut in 0...chars.count {
                let prefix = String(chars.prefix(cut))
                let calls = WebToolProtocolEmulator.parseToolCalls(from: prefix)
                let complete = calls.contains {
                    WebToolProtocolEmulator.canonicalized($0).name == "read_file"
                        && $0.arguments["__mycoder_truncated"] != "1"
                        && $0.arguments["path"] == "a.md"
                }
                guard complete else { continue }
                let visible = ToolProtocolStripping.visibleText(from: prefix)
                #expect(!visible.contains("a.md"),
                        "\(fixture.dialect) cut=\(cut): аргумент протёк: \(visible)")
            }
        }
    }
}
