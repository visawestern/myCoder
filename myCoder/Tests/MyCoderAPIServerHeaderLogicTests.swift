import Testing
@testable import myCoder

/// Чистые edge-ветви разбора HTTP-заголовка `Content-Length`.
/// Не требуют реального сетевого слушателя (в отличие от HTTP end-to-end
/// тестов, которые пропускаются, когда порт занят).
@Suite("MyCoderAPIServer — разбор Content-Length")
struct MyCoderAPIServerHeaderLogicTests {

    @Test("Content-Length: регистр имени, пробелы, первое совпадение")
    func parsesCaseInsensitiveAndTrims() {
        let header = "GET /api/actions HTTP/1.1\r\nHost: x\r\ncontent-length:  42  \r\n\r\n"
        #expect(MyCoderAPIServer.contentLength(in: header) == 42)

        let mixed = "HTTP/1.1\r\nCONTENT-LENGTH:7\r\nContent-Length: 999\r\n\r\n"
        #expect(MyCoderAPIServer.contentLength(in: mixed) == 7, "берётся первое совпадение")
    }

    @Test("Content-Length: нечисло и отсутствие → 0")
    func nonNumericAndMissing() {
        #expect(MyCoderAPIServer.contentLength(in: "GET / HTTP/1.1\r\nContent-Length: abc\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "GET / HTTP/1.1\r\nHost: x\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "") == 0)
    }

    @Test("Content-Length: ключ без значения и без разделителя → 0")
    func malformedLines() {
        #expect(MyCoderAPIServer.contentLength(in: "Content-Length\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "X: 1\r\nContent-Length:\r\n\r\n") == 0)
        #expect(MyCoderAPIServer.contentLength(in: "content-length : 5 \r\n\r\n") == 5)
    }
}
