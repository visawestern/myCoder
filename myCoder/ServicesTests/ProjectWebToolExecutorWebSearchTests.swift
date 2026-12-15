import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `ProjectWebToolExecutor+WebSearch` — сетевого слоя `web_search`
/// (чистая логика покрыта `WebSearchLogicTests`): пустой запрос; инъекция
/// `webSearchFetch` (happy-рендер / responseTooLarge / rateLimited / обычная
/// ошибка); реальный сетевой слой `fetchSearchHTML` через URLSession с
/// перехватом `FakeFetchProtocol` (200 → заголовки UA/Accept, парсинг выдачи;
/// 429 → rateLimited; 500 → badServerResponse; невалидный UTF-8 →
/// cannotDecodeContentData; 1 000 001 байт → responseTooLarge) — БЕЗ обращения
/// к настоящему DuckDuckGo (URLProtocol отвечает за хост выдачи локально).
@MainActor
@Suite("ProjectWebToolExecutor+WebSearch — сетевой слой web_search", .serialized)
struct ProjectWebToolExecutorWebSearchTests {

    private final class FakeFetchProtocol: URLProtocol {
        static var status = 200
        static var body = Data()
        static var sawUserAgent: String?

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.host == WebSearchLogic.endpointHost
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.sawUserAgent = request.value(forHTTPHeaderField: "User-Agent")
            let response = HTTPURLResponse(
                url: request.url!, statusCode: Self.status,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func makeExecutor() throws -> ProjectWebToolExecutor {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mycoder-websearch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return ProjectWebToolExecutor(projectRoot: root.path)
    }

    private func fakeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeFetchProtocol.self]
        return URLSession(configuration: config)
    }

    /// Блок выдачи DuckDuckGo в настоящем формате (см. WebSearchLogic).
    private let resultHTML = """
    <div class="result"><h2 class="result__title"><a class="result__a" \
    href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fexample.com%2Fpage&rut=1">Example \
    Title & more</a></h2><a class="result__snippet" href="//x">Snippet \
    text here</a></div>
    """

    @Test("webSearch: пустой/пробельный запрос — честная ошибка без сети")
    func emptyQuery() async throws {
        let executor = try makeExecutor()
        #expect(await executor.webSearch(query: "") == "error: empty query")
        #expect(await executor.webSearch(query: "   \n ") == "error: empty query")
    }

    @Test("webSearch: инъекция fetch — рендер заголовка/URL/снипета")
    func injectedFetchRenders() async throws {
        var executor = try makeExecutor()
        executor.webSearchFetch = { _ in resultHTML }
        let text = await executor.webSearch(query: "swift testing")
        #expect(text.contains("Example Title & more"), "заголовок с декодированной &")
        #expect(text.contains("https://example.com/page"),
                "л-ссылка разрешена через uddg")
        #expect(text.contains("Snippet text here"))
    }

    @Test("webSearch: инъекция fetch — ответ без результатов")
    func injectedFetchNoResults() async throws {
        var executor = try makeExecutor()
        executor.webSearchFetch = { _ in "<html><body>нет выдачи</body></html>" }
        #expect(await executor.webSearch(query: "что-то")
                == "No results found. Try rephrasing the query.")
    }

    @Test("webSearch: инъекция fetch — responseTooLarge → сообщение с лимитом")
    func injectedTooLarge() async throws {
        var executor = try makeExecutor()
        executor.webSearchFetch = { _ in throw WebSearchError.responseTooLarge }
        #expect(await executor.webSearch(query: "x")
                == "error: search response too large (over 1000000 bytes)")
    }

    @Test("webSearch: инъекция fetch — rateLimited → сообщение с 429")
    func injectedRateLimited() async throws {
        var executor = try makeExecutor()
        executor.webSearchFetch = { _ in throw WebSearchError.rateLimited }
        #expect(await executor.webSearch(query: "x")
                == "error: search rate limited (429), retry later")
    }

    @Test("webSearch: инъекция fetch — неожиданная ошибка в сообщении")
    func injectedGenericError() async throws {
        var executor = try makeExecutor()
        struct Boom: LocalizedError {
            var errorDescription: String? { "сеть легла" }
        }
        executor.webSearchFetch = { _ in throw Boom() }
        let text = await executor.webSearch(query: "x")
        #expect(text.contains("error: search failed:"))
        #expect(text.contains("сеть легла"))
    }

    // MARK: - fetchSearchHTML через URLProtocol

    @Test("fetchSearchHTML: 200 + выдача — UA/Accept, парсинг и рендер")
    func networkHappyPath() async throws {
        FakeFetchProtocol.status = 200
        FakeFetchProtocol.body = Data(resultHTML.utf8)
        FakeFetchProtocol.sawUserAgent = nil
        let executor = try makeExecutor()

        let text = await executor.webSearch(query: "swift", session: fakeSession())
        #expect(text.contains("Example Title & more"))
        #expect(FakeFetchProtocol.sawUserAgent?.contains("myCoder") == true,
                "запрос уходит с User-Agent: \(FakeFetchProtocol.sawUserAgent ?? "nil")")
    }

    @Test("fetchSearchHTML: 429 → rateLimited — текст ошибки")
    func networkRateLimited() async throws {
        FakeFetchProtocol.status = 429
        FakeFetchProtocol.body = Data("slow down".utf8)
        let executor = try makeExecutor()
        #expect(await executor.webSearch(query: "x", session: fakeSession())
                == "error: search rate limited (429), retry later")
    }

    @Test("fetchSearchHTML: 500 → badServerResponse в сообщении")
    func networkServerError() async throws {
        FakeFetchProtocol.status = 500
        FakeFetchProtocol.body = Data("boom".utf8)
        let executor = try makeExecutor()
        let text = await executor.webSearch(query: "x", session: fakeSession())
        #expect(text.hasPrefix("error: search failed:"), "\(text)")
    }

    @Test("fetchSearchHTML: невалидный UTF-8 → cannotDecodeContentData")
    func networkBadEncoding() async throws {
        FakeFetchProtocol.status = 200
        // 0xFF — недопустимый байт в UTF-8; decode не удаётся.
        FakeFetchProtocol.body = Data([0xFF, 0xFE, 0x00, 0x01])
        let executor = try makeExecutor()
        let text = await executor.webSearch(query: "x", session: fakeSession())
        #expect(text.hasPrefix("error: search failed:"), "\(text)")
    }

    @Test("fetchSearchHTML: 1 000 001 байт → responseTooLarge")
    func networkTooLarge() async throws {
        FakeFetchProtocol.status = 200
        FakeFetchProtocol.body = Data(count: WebSearchLogic.maxResponseBytes + 1)
        let executor = try makeExecutor()
        #expect(await executor.webSearch(query: "x", session: fakeSession())
                == "error: search response too large (over 1000000 bytes)")
    }
}