import Foundation
import Synchronization
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие транспортного слоя `RerankerService` (llama.cpp rerank server):
/// `URLSessionRerankTransport.score` — happy (200 + {scores:[n]}), unreachable
/// (ошибка соединения → RerankError.unreachable), не-200 → badResponse с кодом,
/// невалидный JSON → badResponse, count mismatch → badResponse;
/// `LlamaCppReranker.rerank` — guard «≤1 чанка → без изменений», серверный
/// порядок, fail-open (scorerFallback) на ЛЮБУЮ ошибку транспорта (включая
/// count mismatch), fail-strict (fallback=false → входной порядок).
///
/// Существующий `MemoryRerankTests` покрывает fail-open/server-order против
/// фейковых транспорт-заглушек — здесь именно URL-слой и его края.
@Suite("RerankerService — llama.cpp транспорт")
struct RerankTransportTests {

    private enum Reply: Sendable {
        case http(status: Int, body: Data)
        case cannotConnect
    }

    private struct Receipt: Equatable, Sendable {
        let method: String
        let path: String
    }

    private final class FakeRerankProtocol: URLProtocol {
        private struct Scenario {
            let reply: Reply
            var receipts: [Receipt] = []
        }

        private static let scenarios = Mutex<[String: Scenario]>([:])

        static func register(_ host: String, reply: Reply) {
            scenarios.withLock { $0[host] = Scenario(reply: reply) }
        }

        static func remove(_ host: String) {
            _ = scenarios.withLock { $0.removeValue(forKey: host) }
        }

        static func receipts(for host: String) -> [Receipt] {
            scenarios.withLock { $0[host]?.receipts ?? [] }
        }

        // This protocol belongs only to the fixture's ephemeral session.
        // Intercept unknown requests too: a miswired fixture cannot fall through to the network.
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url, let host = url.host else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let receipt = Receipt(method: request.httpMethod ?? "", path: url.path)
            let reply = Self.scenarios.withLock { scenarios in
                scenarios[host]?.receipts.append(receipt)
                return scenarios[host]?.reply
            }
            // Call URLProtocolClient outside the lock; callbacks may re-enter Foundation.
            switch reply {
            case .http(let status, let body):
                guard let response = HTTPURLResponse(
                    url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil
                ) else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            case .cannotConnect:
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            case nil:
                Issue.record("Rerank request did not match its fixture host")
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            }
        }

        override func stopLoading() {}
    }

    private struct Fixture {
        let host: String
        let session: URLSession
        let transport: URLSessionRerankTransport

        init(_ reply: Reply) {
            host = "\(UUID().uuidString.lowercased()).invalid"
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [FakeRerankProtocol.self]
            session = URLSession(configuration: config)
            transport = URLSessionRerankTransport(baseURL: URL(string: "http://\(host)")!, session: session)
            FakeRerankProtocol.register(host, reply: reply)
        }

        var receipts: [Receipt] { FakeRerankProtocol.receipts(for: host) }

        func close() {
            session.invalidateAndCancel()
            FakeRerankProtocol.remove(host)
        }
    }

    private func chunk(_ id: String, _ body: String) -> MemoryChunk {
        MemoryChunk(id: id, title: id, body: body)
    }

    // MARK: - URLSessionRerankTransport

    @Test("score: 200 + {scores} — POST /rerank, баллы по порядку документов")
    func transportHappy() async throws {
        let fixture = Fixture(.http(status: 200, body: Data(#"{"scores":[0.1,0.9,0.5]}"#.utf8)))
        defer { fixture.close() }

        let scores = try await fixture.transport.score(query: "q", documents: ["a", "b", "c"])

        #expect(scores == [0.1, 0.9, 0.5])
        #expect(fixture.receipts == [Receipt(method: "POST", path: "/rerank")])
    }

    @Test("score: сервер недоступен — unreachable с текстом ошибки")
    func transportUnreachable() async {
        let fixture = Fixture(.cannotConnect)
        defer { fixture.close() }
        do {
            _ = try await fixture.transport.score(query: "q", documents: ["a"])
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
        let fixture = Fixture(.http(status: 500, body: Data("boom".utf8)))
        defer { fixture.close() }
        do {
            _ = try await fixture.transport.score(query: "q", documents: ["a"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("HTTP 500"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("score: не-JSON тело — badResponse")
    func transportBadJSON() async {
        let fixture = Fixture(.http(status: 200, body: Data("<html>not json</html>".utf8)))
        defer { fixture.close() }
        do {
            _ = try await fixture.transport.score(query: "q", documents: ["a"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("expected {scores:[n]} for n documents"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("score: scores не той длины — badResponse")
    func transportCountMismatch() async {
        let fixture = Fixture(.http(status: 200, body: Data(#"{"scores":[0.5]}"#.utf8)))
        defer { fixture.close() }
        do {
            _ = try await fixture.transport
                .score(query: "q", documents: ["a", "b"])
            Issue.record("Expected badResponse")
        } catch let error as RerankError {
            #expect(error == .badResponse("expected {scores:[n]} for n documents"))
        } catch {
            Issue.record("Expected RerankError, got \(error)")
        }
    }

    @Test("Concurrent sessions keep their own scores and request receipts")
    func concurrentFixturesStayIndependent() async throws {
        let one = Fixture(.http(status: 200, body: Data(#"{"scores":[0.1,0.9]}"#.utf8)))
        let two = Fixture(.http(status: 200, body: Data(#"{"scores":[0.8,0.2]}"#.utf8)))
        defer {
            one.close()
            two.close()
        }

        async let first = one.transport.score(query: "alpha", documents: ["a", "b"])
        async let second = two.transport.score(query: "beta", documents: ["c", "d"])
        let results = try await (first, second)

        #expect(results.0 == [0.1, 0.9])
        #expect(results.1 == [0.8, 0.2])
        #expect(one.receipts == [Receipt(method: "POST", path: "/rerank")])
        #expect(two.receipts == [Receipt(method: "POST", path: "/rerank")])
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
