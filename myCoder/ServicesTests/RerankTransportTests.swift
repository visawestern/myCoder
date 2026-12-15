import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие транспортного слоя `RerankerService` (llama.cpp rerank server):
/// `URLSessionRerankTransport.score` — happy (200 + {scores:[n]}), unreachable
/// (закрытый порт → RerankError.unreachable), не-200 → badResponse с кодом,
/// невалидный JSON → badResponse, count mismatch → badResponse;
/// `LlamaCppReranker.rerank` — guard «≤1 чанка → без изменений», серверный
/// порядок, fail-open (scorerFallback) на ЛЮБУЮ ошибку транспорта (включая
/// count mismatch), fail-strict (fallback=false → входной порядок).
///
/// Существующий `MemoryRerankTests` покрывает fail-open/server-order против
/// фейковых транспорт-заглушек — здесь именно URL-слой и его края.
@Suite("RerankerService — llama.cpp транспорт", .serialized)
struct RerankTransportTests {

    private final class FakeRerankProtocol: URLProtocol {
        static var status = 200
        static var body = Data()
        static var sawMethod = ""
        static var sawPath = ""

        override class func canInit(with request: URLRequest) -> Bool {
            request.url?.path.hasSuffix("/rerank") == true
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            Self.sawMethod = request.httpMethod ?? ""
            Self.sawPath = request.url?.path ?? ""
            let response = HTTPURLResponse(
                url: request.url!, statusCode: Self.status,
                httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Self.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    private func fakeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FakeRerankProtocol.self]
        return URLSession(configuration: config)
    }

    private func transport(session: URLSession) -> URLSessionRerankTransport {
        URLSessionRerankTransport(baseURL: URL(string: "http://127.0.0.1:9999")!,
                                  session: session)
    }

    private func chunk(_ id: String, _ body: String) -> MemoryChunk {
        MemoryChunk(id: id, title: id, body: body)
    }

    // MARK: - URLSessionRerankTransport

    @Test("score: 200 + {scores} — POST /rerank, баллы по порядку документов")
    func transportHappy() async throws {
        FakeRerankProtocol.status = 200
        FakeRerankProtocol.body = Data(#"{"scores":[0.1,0.9,0.5]}"#.utf8)

        let scores = try await transport(session: fakeSession())
            .score(query: "q", documents: ["a", "b", "c"])

        #expect(scores == [0.1, 0.9, 0.5])
        #expect(FakeRerankProtocol.sawMethod == "POST")
        #expect(FakeRerankProtocol.sawPath == "/rerank")
    }

    @Test("score: сервер недоступен — unreachable с текстом ошибки")
    func transportUnreachable() async {
        // Реальный закрытый порт (без перехвата): connect бросает быстро.
        do {
            _ = try await URLSessionRerankTransport(
                baseURL: URL(string: "http://127.0.0.1:1")!,
                session: .shared
            ).score(query: "q", documents: ["a"])
            Issue.record("Expected unreachable")
        } catch let error as RerankError {
            if case .unreachable(let message) = error {
                #expect(!message.isEmpty)
            } else {
                Issue.record("Expected unreachable, got \(error)")
            }
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("score: 500 — badResponse с кодом")
    func transportServerError() async {
        FakeRerankProtocol.status = 500
        FakeRerankProtocol.body = Data("boom".utf8)
        do {
            _ = try await transport(session: fakeSession()).score(query: "q", documents: ["a"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("HTTP 500"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("score: не-JSON тело — badResponse")
    func transportBadJSON() async {
        FakeRerankProtocol.status = 200
        FakeRerankProtocol.body = Data("<html>not json</html>".utf8)
        do {
            _ = try await transport(session: fakeSession()).score(query: "q", documents: ["a"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("expected {scores:[n]} for n documents"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("score: scores не той длины — badResponse")
    func transportCountMismatch() async {
        FakeRerankProtocol.status = 200
        FakeRerankProtocol.body = Data(#"{"scores":[0.5]}"#.utf8)
        do {
            _ = try await transport(session: fakeSession())
                .score(query: "q", documents: ["a", "b"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("expected {scores:[n]} for n documents"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    // MARK: - LlamaCppReranker

    @Test("rerank: один чанк — без транспорта, без изменений")
    func rerankSingleChunk() async throws {
        struct Exploding: RerankTransport {
            func score(query: String, documents: [String]) async throws -> [Double] {
                Issue.record("transport must not be called for ≤1 chunk")
                return [1.0]
            }
        }
        let single = [chunk("only", "text")]
        let ranked = await LlamaCppReranker(transport: Exploding())
            .rerank(query: "q", chunks: single)
        #expect(ranked.map(\.id) == ["only"])
    }

    @Test("rerank: fallback=false — входной порядок при ошибке транспорта")
    func rerankStrictFallback() async {
        let chunks = [chunk("a", "SQLite history"), chunk("b", "weather")]
        let strict = LlamaCppReranker(transport: FailingRerankTransport(),
                                      scorerFallback: false)
        let ranked = await strict.rerank(query: "q", chunks: chunks)
        #expect(ranked.map(\.id) == ["a", "b"], "fallback off — порядок не трогаем")
    }

    @Test("rerank: count mismatch транспорта — fail-open к scorer-порядку")
    func rerankMismatchFailOpen() async throws {
        struct WrongCount: RerankTransport {
            func score(query: String, documents: [String]) async throws -> [Double] {
                [0.9] // меньше документов → badResponse
            }
        }
        let chunks = [chunk("a", "SQLite WAL history"), chunk("b", "weather report")]
        let reranker = LlamaCppReranker(transport: WrongCount(), scorerFallback: true)
        let ranked = await reranker.rerank(query: "SQLite history", chunks: chunks)
        #expect(ranked.first?.id == "a", "scorer-порядок: релевантный первый")
        #expect(ranked.count == 2)
    }
}