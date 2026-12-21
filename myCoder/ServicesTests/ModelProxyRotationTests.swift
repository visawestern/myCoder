import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Owner 2026-12-13: настройка прокси — список, по которому запросы к
/// моделям идут по кругу; локальные модели — напрямую.
@Suite("Список прокси для моделей")
struct ModelProxyRotationTests {

    private let remote = URL(string: "https://api.example.com/v1/chat/completions")!

    @Test("Список разбирается построчно, неверные строки пропускаются")
    func parsesList() {
        let list = ModelProxyLogic.parse("""
        10.0.0.1:3128
        http://proxy.one:8000, socks5://user:p%40ss@sock.two
        https://secure.three  # комментарий
        ftp://bad.example
        not a proxy:99999
        10.0.0.1:3128
        """)
        #expect(list.map(\.label) == [
            "http://10.0.0.1:3128",
            "http://proxy.one:8000",
            "socks5://sock.two:1080",
            "https://secure.three:443",
        ])
        #expect(list[2].user == "user")
        #expect(list[2].password == "p@ss")
        #expect(ModelProxyLogic.parse("").isEmpty)
    }

    @Test("Локальные модели идут напрямую")
    func localGoesDirect() {
        for raw in ["http://localhost:11434/v1", "http://127.0.0.1:1234", "http://[::1]:8080",
                    "http://my-mac.local:8080"] {
            #expect(!ModelProxyLogic.usesProxy(URL(string: raw)!), "\(raw)")
        }
        #expect(ModelProxyLogic.usesProxy(remote))
        let rotation = ModelProxyRotation(text: "p1:1")
        #expect(rotation.next(for: URL(string: "http://localhost:11434")!) == nil)
    }

    @Test("Запросы идут по кругу, упавший прокси пропускается минуту")
    func rotatesAndSkipsFailed() {
        let rotation = ModelProxyRotation(text: "a:1\nb:2\nc:3")
        let now = Date()
        #expect(rotation.next(for: remote, now: now)?.host == "a")
        #expect(rotation.next(for: remote, now: now)?.host == "b")
        #expect(rotation.next(for: remote, now: now)?.host == "c")
        #expect(rotation.next(for: remote, now: now)?.host == "a")
        rotation.markFailed(ModelProxyLogic.endpoint(from: "b:2")!, now: now)
        #expect(rotation.next(for: remote, now: now)?.host == "c")
        #expect(rotation.next(for: remote, now: now)?.host == "a")
        let later = now.addingTimeInterval(ModelProxyRotation.cooldown + 1)
        #expect(rotation.next(for: remote, now: later)?.host == "b")
    }

    @Test("Пустой список — напрямую; смена настройки сразу меняет список")
    func emptyAndUpdate() {
        let rotation = ModelProxyRotation(text: "")
        #expect(rotation.next(for: remote) == nil)
        rotation.update(text: "x:9")
        #expect(rotation.next(for: remote)?.host == "x")
        rotation.update(text: "")
        #expect(rotation.next(for: remote) == nil)
    }

    @Test("Запросы к моделям берут сессию из списка прокси")
    func transportsUseRotation() throws {
        let client = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/DirectChatClient.swift")
        let streamer = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/DirectChatStreamer.swift")
        let state = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+Settings.swift")
        #expect(client.contains("ModelProxyRotation.shared.session("))
        #expect(streamer.contains("ModelProxyRotation.shared.session("))
        #expect(state.contains("ModelProxyRotation.shared.update(text: newValue.httpProxy)"))
    }
}
