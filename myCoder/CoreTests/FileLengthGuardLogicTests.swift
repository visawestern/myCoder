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
}
