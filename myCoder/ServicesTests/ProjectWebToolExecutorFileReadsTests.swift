import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@Suite("ProjectWebToolExecutor файловые чтения")
struct ProjectWebToolExecutorFileReadsTests {

    @Test("imageMIME: расширения")
    func imageMIME() {
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "png") == "image/png")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "JPG") == "image/jpeg")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "jpeg") == "image/jpeg")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "gif") == "image/gif")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "webp") == "image/webp")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "bmp") == "image/bmp")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "tiff") == "image/tiff")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "tif") == "image/tiff")
        #expect(ProjectWebToolExecutor.imageMIME(forExtension: "foo") == "image/png")
    }

    @Test("parseAttachedImage: валидный маркер")
    func parseAttachedImageValid() {
        let data = Data("hello".utf8)
        let b64 = data.base64EncodedString()
        let result = "ATTACHED_IMAGE:image/png:\(b64)"
        let parsed = ProjectWebToolExecutor.parseAttachedImage(from: result)
        #expect(parsed?.mime == "image/png")
        #expect(parsed?.data == data)
    }

    @Test("parseAttachedImage: без префикса → nil")
    func parseAttachedImageNoPrefix() {
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "foo") == nil)
    }

    @Test("parseAttachedImage: пустой mime → nil")
    func parseAttachedImageEmptyMime() {
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "ATTACHED_IMAGE::AAAA") == nil)
    }

    @Test("parseAttachedImage: невалидный base64 → nil")
    func parseAttachedImageBadBase64() {
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "ATTACHED_IMAGE:image/png:!!!") == nil)
    }

    @Test("parseAttachedImage: нет второго сегмента → nil")
    func parseAttachedImageNoColon() {
        #expect(ProjectWebToolExecutor.parseAttachedImage(from: "ATTACHED_IMAGE:image/png") == nil)
    }

    @Test("windowedRead: offset за пределами")
    func windowedReadOffsetBeyond() {
        let r = ProjectWebToolExecutor.windowedRead("a\nb", path: "p.txt", offset: 10, limit: nil)
        #expect(r.contains("beyond the end"))
    }

    @Test("windowedRead: базовое окно")
    func windowedReadBasic() {
        let content = "l1\nl2\nl3\nl4"
        let r = ProjectWebToolExecutor.windowedRead(content, path: "p.txt", offset: 2, limit: 2)
        #expect(r.contains("lines 2–3"))
        #expect(r.contains("l2"))
        #expect(r.contains("l3"))
        #expect(!r.contains("l4"))
    }

    @Test("windowedRead: limit nil → до конца")
    func windowedReadNoLimit() {
        let content = "l1\nl2"
        let r = ProjectWebToolExecutor.windowedRead(content, path: "p.txt", offset: 1, limit: nil)
        #expect(r.contains("lines 1–2"))
        #expect(r.contains("l2"))
    }

    @Test("windowedRead: offset <= 0 нормализуется к 1")
    func windowedReadOffsetZero() {
        let content = "l1\nl2"
        let r = ProjectWebToolExecutor.windowedRead(content, path: "p.txt", offset: 0, limit: nil)
        #expect(r.contains("lines 1–2"))
    }

    @Test("windowedRead: лимит больше total")
    func windowedReadLimitTooBig() {
        let content = "l1\nl2"
        let r = ProjectWebToolExecutor.windowedRead(content, path: "p.txt", offset: 1, limit: 100)
        #expect(r.contains("lines 1–2"))
    }

    @Test("windowedRead: truncation при >8000 символов")
    func windowedReadTruncation() {
        let content = String(repeating: "a", count: 9000)
        let r = ProjectWebToolExecutor.windowedRead(content, path: "p.txt", offset: 1, limit: nil)
        #expect(r.contains("truncated within window"))
    }

    @Test("webBoundedRead: короткий контент без изменений")
    func webBoundedReadShort() {
        let content = "short"
        #expect(ProjectWebToolExecutor.webBoundedRead(content, path: "p.txt") == content)
    }

    @Test("webBoundedRead: длинный контент обрезается")
    func webBoundedReadLong() {
        let content = String(repeating: "b", count: 9000)
        let r = ProjectWebToolExecutor.webBoundedRead(content, path: "p.txt")
        #expect(r.count < content.count)
        #expect(r.contains("truncated"))
    }
}
