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
        for path in ["/api/providers", "/api/chats", "/api/messages", "/api/markdown-perf", "/api/prompt-archive"] {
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

    @Test("все остальные маршруты диспатчатся без краша (пустое тело)")
    func allRoutesDispatch() async {
        let cases: [(String, String)] = [
            ("POST", "/api/action"),
            ("POST", "/api/send"),
            ("POST", "/api/select"),
            ("POST", "/api/refresh-models"),
            ("POST", "/api/evaluate"),
            ("GET", "/api/webviews"),
            ("POST", "/api/save-session"),
            ("GET", "/api/inspect"),
            ("POST", "/api/inspect"),
            ("GET", "/api/debug/cursor"),
            ("POST", "/api/discover-models"),
            ("POST", "/api/add-account"),
            ("POST", "/api/add-vendor"),
            ("POST", "/api/web-login-check"),
            ("GET", "/api/web-login-status"),
            ("POST", "/api/open-login"),
            ("POST", "/api/send-and-wait"),
            ("POST", "/api/update-provider-url"),
            ("POST", "/api/set-web-model"),
            ("GET", "/api/prompt-archive"),
            ("GET", "/api/scroll"),
            ("POST", "/api/scroll"),
            ("GET", "/api/screenshot"),
            ("POST", "/api/context-preview"),
        ]
        for (method, path) in cases {
            let response = await server.routeRequest(method: method, path: path, body: "", query: "")
            #expect(!response.isEmpty, "\(method) \(path) вернул пустой ответ")
        }
    }
}
