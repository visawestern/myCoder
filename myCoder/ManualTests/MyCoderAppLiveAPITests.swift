import Testing
import Foundation
@testable import myCoder

/// Живые read-only запросы к РЕАЛЬНОМУ myCoder API на 127.0.0.1.
/// Включается только явно: `MYCODER_LIVE_TESTS=1 swift test --filter MyCoderAppLiveAPITests`.
/// Приложением должно быть запущено (open myCoder.app). Не шлём POST /api/send
/// и /api/action — они изменили бы состояние живого чата.
///
/// Порт клиент берёт тем же правилом, что и сервер приложения
/// (`MyCoderAPIServer.configuredPort`: штатный порт или `MYCODER_API_PORT`),
/// а не повторяет номер литералом (книга, п. 6.6): второй экземпляр
/// myCoder с другим портом проверяется той же командой с этой переменной.
@Suite("MyCoder API live (реальное приложение, штатный порт)",
       .enabled(if: ManualTestGate.isEnabled && ProcessInfo.processInfo.environment["MYCODER_LIVE_TESTS"] == "1"))
struct MyCoderAppLiveAPITests {
    private let base = "http://127.0.0.1:\(MyCoderAPIServer.configuredPort())"
    /// Токен API (аудит C4): `MYCODER_API_TOKEN` или `~/.mycoder/api-token`.
    private let token: String = (try? MyCoderAPIToken.loadOrCreate()) ?? ""

    private func getJSON(_ path: String) throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw URLError(.badURL) }
        let (data, resp) = try URLSession.shared.dataTaskSync(url, token: token)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    @Test("GET /api/state возвращает словарь")
    func stateLive() throws {
        let json = try getJSON("/api/state")
        #expect(!json.isEmpty)
    }

    @Test("GET /api/providers возвращает словарь/массив")
    func providersLive() throws {
        guard let url = URL(string: base + "/api/providers") else { return }
        let (data, resp) = try URLSession.shared.dataTaskSync(url, token: token)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
        #expect(!data.isEmpty)
    }

    @Test("GET /api/chats отвечает 200")
    func chatsLive() throws {
        guard let url = URL(string: base + "/api/chats") else { return }
        let (_, resp) = try URLSession.shared.dataTaskSync(url, token: token)
        #expect((resp as? HTTPURLResponse)?.statusCode == 200)
    }
}

private extension URLSession {
    func dataTaskSync(_ url: URL, token: String) throws -> (Data, URLResponse) {
        var result: (Data, URLResponse)?
        var error: Error?
        let sem = DispatchSemaphore(value: 0)
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: MyCoderAPIToken.headerName)
        dataTask(with: request) { data, resp, err in
            error = err
            if let data, let resp { result = (data, resp) }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 5)
        if let error { throw error }
        guard let result else { throw URLError(.timedOut) }
        return result
    }
}
