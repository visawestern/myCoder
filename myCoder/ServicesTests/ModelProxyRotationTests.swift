import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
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

    @Test("Сетевые пути используют очередность прокси и правильные лимиты URLSession")
    func directAndStreamShareRotation() throws {
        // Resolve sessions only: no data tasks, sockets, settings or live keys.
        let rotation = ModelProxyRotation(text: "first.invalid:8010\nsecond.invalid:8020")
        let direct = URLSessionDirectChatTransport(requestTimeout: 17, resourceTimeout: 83)
        let (directSession, first) = direct.routedSession(for: remote, rotation: rotation)
        let (streamSession, second) = DirectChatStreamer.routedSession(
            for: remote, timeout: 61, overrideSession: nil, rotation: rotation)
        let (reused, again) = direct.routedSession(for: remote, rotation: rotation)
        #expect(first?.host == "first.invalid")
        #expect(second?.host == "second.invalid")
        #expect(again == first)
        #expect(directSession !== direct.session)
        #expect(reused === directSession)
        #expect(directSession.configuration.timeoutIntervalForRequest == 17)
        #expect(directSession.configuration.timeoutIntervalForResource == 83)
        #expect(streamSession.configuration.timeoutIntervalForRequest == 61)
        #expect(streamSession.configuration.timeoutIntervalForResource == 61)

        let (differentBudget, sameProxy) = DirectChatStreamer.routedSession(
            for: remote, timeout: 62, overrideSession: nil, rotation: rotation)
        #expect(sameProxy == second)
        #expect(differentBudget !== streamSession)
        #expect(differentBudget.configuration.timeoutIntervalForRequest == 62)
        #expect(differentBudget.configuration.timeoutIntervalForResource == 62)
    }

    @Test("Явная сессия и локальный адрес не расходуют следующий прокси")
    func explicitAndLocalStayDirect() throws {
        let rotation = ModelProxyRotation(text: "first.invalid:8010\nsecond.invalid:8020")
        let local = try #require(URL(string: "http://127.0.0.1:1"))
        let transport = URLSessionDirectChatTransport(timeout: 35)
        let explicit = URLSession(configuration: .ephemeral)
        let (chosen, unexpectedProxy) = DirectChatStreamer.routedSession(
            for: remote, timeout: 52, overrideSession: explicit, rotation: rotation)
        #expect(chosen === explicit)
        #expect(unexpectedProxy == nil)
        let (localSession, localProxy) = transport.routedSession(for: local, rotation: rotation)
        #expect(localSession === transport.session)
        #expect(localProxy == nil)
        let (localStream, streamProxy) = DirectChatStreamer.routedSession(
            for: local, timeout: 52, overrideSession: nil, rotation: rotation)
        #expect(streamProxy == nil)
        #expect(localStream.configuration.timeoutIntervalForRequest == 52)
        #expect(localStream.configuration.timeoutIntervalForResource == 52)
        #expect(transport.routedSession(for: remote, rotation: rotation).1?.host == "first.invalid")
        rotation.update(text: "")
        let (fallback, removedProxy) = transport.routedSession(for: remote, rotation: rotation)
        #expect(fallback === transport.session)
        #expect(removedProxy == nil)
    }

    @Test("Настройки модели обновляют общую очередь прокси")
    func settingsApplyRotationList() throws {
        let state = try RepoRoot.sourceText("myCoder/Sources/UILayer/App/AppState+Settings.swift")
        #expect(state.contains("ModelProxyRotation.shared.update(text: newValue.httpProxy)"))
    }
}
