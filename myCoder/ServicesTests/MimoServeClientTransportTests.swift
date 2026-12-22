import Testing
import Foundation
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Transport-ветви `MimoServeClient` через инъецированную `URLSession`
/// (URLProtocol-фейк, без сети): HTTP-ошибки, decode и connection-failure.
/// Сценарий в уникальном хосте — parallel suite'ы не перезаписывают состояние.
@Suite("MimoServeClient — transport (URLSession DI)")
struct MimoServeClientTransportTests {

    @Test("health: 200 + JSON — реальный decode")
    func healthDecodes() async throws {
        let fixture = MimoServeURLFixture(status: 200, body: Data(#"{"healthy":true,"version":"1.2"}"#.utf8))
        defer { fixture.close() }
        let response = try await fixture.client.health()
        #expect(response.healthy == true)
        #expect(response.version == "1.2")
    }

    @Test("health: HTTP 500 → httpError(statusCode: 500)")
    func healthHTTPError() async {
        let fixture = MimoServeURLFixture(status: 500, body: Data("boom".utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.client.health()
            Issue.record("ожидалась HTTP-ошибка")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 500)
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }

    @Test("sessions: битый JSON → ошибка decode")
    func sessionsDecodeError() async {
        let fixture = MimoServeURLFixture(status: 200, body: Data("not json".utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.client.sessions()
            Issue.record("ожидалась ошибка decode")
        } catch is DecodingError {
            // get() бросает сырой DecodingError из JSONDecoder — это честный отказ.
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }

    @Test("post: HTTP 404 → httpError ( план LINES POST ветви )")
    func postHTTPError() async {
        let fixture = MimoServeURLFixture(status: 404, body: Data("nope".utf8))
        defer { fixture.close() }
        do {
            _ = try await fixture.client.abortSession(id: "s1")
            Issue.record("ожидалась HTTP-ошибка")
        } catch let error as MimoServeError {
            guard case .httpError(let code, _) = error else {
                Issue.record("неверная ошибка: \(error)")
                return
            }
            #expect(code == 404)
        } catch {
            Issue.record("неверный тип ошибки: \(error)")
        }
    }

    @Test("Parallel MiMo sessions keep distinct response and request evidence")
    func parallelHealthFixturesStayIsolated() async throws {
        let first = MimoServeURLFixture(status: 200,
                                       body: Data(#"{"healthy":true,"version":"fixture-a"}"#.utf8))
        let second = MimoServeURLFixture(status: 200,
                                        body: Data(#"{"healthy":true,"version":"fixture-b"}"#.utf8))
        defer {
            first.close()
            second.close()
        }

        async let a = first.client.health()
        async let b = second.client.health()
        let responses = try await (a, b)

        #expect(responses.0.version == "fixture-a")
        #expect(responses.1.version == "fixture-b")
        let health = MimoServeURLFixture.RequestReceipt(method: "GET", path: "/global/health")
        #expect(first.requests == [health])
        #expect(second.requests == [health])
    }
}
