import Foundation
import Testing
@testable import myCoder

/// Прямое покрытие таблицы роутов `routeRequest` без сетевого listener
/// (порт 8766 может быть занят реальным приложением). only read-only маршруты.
@Suite("MyCoderAPIServer — routeRequest read-only ветви")
struct MyCoderAPIServerRouteTests {

    private let server = MyCoderAPIServer.shared

    private func status(_ body: String) -> String {
        String(body.prefix(32))
    }

    @Test("read-only GET-роуты отвечают 200 JSON")
    func readOnlyGets() async {
        for path in ["/api/providers", "/api/chats", "/api/messages", "/api/markdown-perf"] {
            let response = await server.routeRequest(method: "GET", path: path, body: "")
            #expect(status(response).contains("200"), "\(path) → \(status(response))")
        }
    }

    @Test("неизвестный роут → 404")
    func unknownRoute() async {
        let response = await server.routeRequest(method: "GET", path: "/api/does-not-exist", body: "")
        #expect(status(response).contains("404"))
    }

    @Test("POST markdown-perf/reset → ok")
    func resetMarkdownPerf() async {
        let response = await server.routeRequest(method: "POST", path: "/api/markdown-perf/reset", body: "")
        #expect(response.contains("ok"))
    }
}
