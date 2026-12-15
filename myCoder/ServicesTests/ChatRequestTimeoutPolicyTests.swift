import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices
import MyCoderTestSupport

/// Медленная модель может не отдавать ни байта 5–20 минут. Наш код не должен
/// обрывать такой запрос: соединение закрывает только сервер (owner directive
/// 2026-12-03). Эти тесты фиксируют политику на уровне чистых констант и
/// реальных URLSession-конфигураций, а не комментариев.
@Suite("Медленные запросы ждут сервер, а не наш таймаут")
struct ChatRequestTimeoutPolicyTests {

    @Test("Общая политика — практически бесконечное ожидание")
    func policyIsEffectivelyInfinite() {
        #expect(ChatNetworkTimeouts.noTimeout >= 60 * 60 * 24 * 365)
    }

    @Test("DirectChatStreamer по умолчанию не обрывает медленную модель")
    func streamerDefaultIsNoTimeout() {
        #expect(DirectChatStreamer.defaultTimeout == ChatNetworkTimeouts.noTimeout)
    }

    @Test("URLSessionDirectChatTransport по умолчанию не обрывает запрос")
    func transportDefaultIsNoTimeout() {
        let transport = URLSessionDirectChatTransport()
        #expect(transport.session.configuration.timeoutIntervalForRequest
            == ChatNetworkTimeouts.noTimeout)
        #expect(transport.session.configuration.timeoutIntervalForResource
            == ChatNetworkTimeouts.noTimeout)
    }

    @Test("MimoServeClient.sendMessage использует долгоживущую сессию")
    func mimoSendUsesLongRunningSession() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/MimoServeClient.swift")
        #expect(source.contains("longRunningSession"))
        #expect(!source.contains("request.timeoutInterval = 600"))
    }

    @Test("SSE-поток не рвётся через 5/10 минут тишины")
    func sseHasNoFiniteCutoff() throws {
        let source = try RepoRoot.sourceText("myCoder/Sources/ServicesLayer/SSEClient.swift")
        #expect(source.contains("ChatNetworkTimeouts.noTimeout"))
        #expect(!source.contains("timeoutIntervalForRequest = 300"))
        #expect(!source.contains("timeoutIntervalForResource = 600"))
    }

    @Test("У серверного хода нет 90-секундного предохранителя")
    func serveTurnHasNo90SecondCutoff() throws {
        let loop = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+ToolLoop.swift")
        #expect(!loop.contains("90_000_000_000"))
        #expect(!loop.contains("startServeTimeout"))
        let send = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+DirectSend.swift")
        #expect(!send.contains("startServeTimeout"))
    }

    @Test("Сжатие истории не режется пятиминутным таймаутом")
    func compactionHasNoFiniteCutoff() {
        #expect(ConversationCompactionLogic.summaryRequestTimeout
            == ChatNetworkTimeouts.noTimeout)
    }
}
