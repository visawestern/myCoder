import Testing
import Foundation
@testable import MyCoderCore

@Suite("FileLengthGuardLogic")
struct FileLengthGuardLogicTests {
    @Test("lineCount: пустая строка → 0")
    func lineCountEmpty() {
        #expect(FileLengthGuardLogic.lineCount("") == 0)
    }

    @Test("lineCount: один перенос")
    func lineCountOne() {
        #expect(FileLengthGuardLogic.lineCount("a\n") == 1)
    }

    @Test("lineCount: без финального переноса")
    func lineCountNoTrailing() {
        #expect(FileLengthGuardLogic.lineCount("a\nb") == 1)
    }

    @Test("lineCount: несколько")
    func lineCountMulti() {
        #expect(FileLengthGuardLogic.lineCount("a\nb\nc\n") == 3)
    }

    @Test("isSourceFile: известные расширения")
    func isSourceFileKnown() {
        #expect(FileLengthGuardLogic.isSourceFile("foo.swift"))
        #expect(FileLengthGuardLogic.isSourceFile("FOO.SWIFT"))
        #expect(FileLengthGuardLogic.isSourceFile("/a/b/c.ts"))
    }

    @Test("isSourceFile: неизвестные → false")
    func isSourceFileUnknown() {
        #expect(!FileLengthGuardLogic.isSourceFile("foo.md"))
        #expect(!FileLengthGuardLogic.isSourceFile("foo.txt"))
        #expect(!FileLengthGuardLogic.isSourceFile("noext"))
    }

    @Test("refusal: не-исходный файл → nil")
    func refusalNonSource() {
        #expect(FileLengthGuardLogic.refusal(action: "edit", path: "foo.md", content: String(repeating: "a\n", count: 700)) == nil)
    }

    @Test("refusal: в пределах лимита → nil")
    func refusalWithin() {
        #expect(FileLengthGuardLogic.refusal(action: "edit", path: "foo.swift", content: "a\nb\n") == nil)
    }

    @Test("refusal: превышение → сообщение")
    func refusalOver() {
        let content = String(repeating: "a\n", count: 601)
        let r = FileLengthGuardLogic.refusal(action: "edit", path: "foo.swift", content: content)
        #expect(r != nil)
        #expect(r?.contains("refused") == true)
        #expect(r?.contains("601 lines") == true)
    }

    @Test("refusal: ровно лимит → nil")
    func refusalExact() {
        let content = String(repeating: "a\n", count: 600)
        #expect(FileLengthGuardLogic.refusal(action: "edit", path: "foo.swift", content: content) == nil)
    }

    @Test("Standalone overrides the budget on all three operations only when requested")
    func standalone() {
        let body = String(repeating: "x\n", count: 601)
        for (action, prompt) in [("write_file", "Сделай standalone HTML"), ("edit_file", "в одном файле"), ("append_file", "single-file HTML")] {
            #expect(FileLengthGuardLogic.refusal(action: action, path: "index.html", content: body,
                singleFile: FileLengthGuardLogic.requestsSingleFile(prompt)) == nil)
            #expect(FileLengthGuardLogic.refusal(action: action, path: "index.html", content: body) != nil)
        }
        #expect(!FileLengthGuardLogic.requestsSingleFile("implement modules"))
    }

    @Test("Negated, quoted and discussed single-file phrases cannot waive the real module budget", arguments: [
        "Do not create a standalone HTML file. Use separate modules.",
        "Don't make it a single-file application.",
        "Не создавай standalone файл.",
        "Сделай не в одном файле, а отдельными модулями.",
        "В одном файле делать не надо.",
        "Standalone HTML is not needed.",
        "Explain the phrase standalone HTML.",
        "Он сказал: Создай standalone файл",
        "Example: \"Create a standalone HTML file\". Implement separate modules.",
        "Пример: «сделай в одном файле». Теперь раздели на модули.",
        "The docs show `single-file HTML`; keep the normal modules.",
        "Code sample:\n~~~\nCreate a standalone HTML file\n~~~\nImplement modules.",
        "What does standalone mean?",
        "Standalone HTML is just an example.",
        "Create a standalone HTML file. Cancel that.",
        "Create a plan to compare standalone HTML approaches.",
        "Create an explanation of single-file formats.",
        "Create a standalone mode for chat.",
        "Build a standalone agent with multiple modules.",
        "I want to compare single-file HTML.",
        "Single-file HTML?"
    ])
    func noImplicitStandaloneException(_ request: String) {
        let body = String(repeating: "x\n", count: 601)
        let exception = FileLengthGuardLogic.requestsSingleFile(request)
        #expect(!exception)
        for tool in ["write_file", "edit_file", "append_file"] {
            let refusal = FileLengthGuardLogic.refusal(action: tool, path: "index.html", content: body,
                singleFile: exception)
            #expect(refusal?.contains("601 lines") == true)
        }
    }

    @Test("Actual positive format requests survive unrelated project restrictions and literal file examples", arguments: [
        "Create a standalone HTML file. Keep the entire result in one file.",
        "Update the standalone HTML file without splitting it.",
        "Could you make a standalone HTML file?",
        "Single-file HTML",
        "в одном файле",
        "Сделай standalone HTML: Views/result.html\nБез сети; не меняй README.",
        "Создай standalone файл fixtures/result.html. Не трогай README.md.",
        "Don't split the code; keep one file.",
        "Create HTML: all code in one file.",
        "Сделай standalone HTML, без сетевых запросов.",
        "Самодостаточный HTML",
        "Create HTML without network access in one file.",
        "Создай без сетевых запросов standalone HTML.",
        "Нужен standalone HTML.",
        "Build a standalone app in one HTML file.",
        "- Single-file HTML"
    ])
    func explicitStandaloneException(_ request: String) {
        let body = String(repeating: "x\n", count: 601)
        let exception = FileLengthGuardLogic.requestsSingleFile(request)
        #expect(exception)
        for tool in ["write_file", "edit_file", "append_file"] {
            #expect(FileLengthGuardLogic.refusal(action: tool, path: "index.html", content: body,
                singleFile: exception) == nil)
        }
    }
}
