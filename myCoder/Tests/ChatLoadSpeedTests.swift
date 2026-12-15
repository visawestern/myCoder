import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Скорость открытия чата (owner 2026-12-12: «глюки по долгой загрузке
/// чата и сообщений»).
@Suite("Чат — скорость открытия и загрузки")
struct ChatLoadSpeedTests {

    @Test("Локальный UUID-чат не ждёт сервер, серверный чат спрашивает")
    func localSessionSkipsServer() {
        let local = UUID().uuidString
        #expect(!SessionHistorySourceLogic.asksServer(sessionID: local, serverConnected: true))
        #expect(SessionHistorySourceLogic.asksServer(sessionID: "ses_123", serverConnected: true))
        #expect(!SessionHistorySourceLogic.asksServer(sessionID: "ses_123", serverConnected: false))
    }

    @Test("Открытие чата идёт через выбор источника, навигатор не грузится дважды")
    func sendWiring() throws {
        let send = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+Send.swift")
        #expect(send.contains("SessionHistorySourceLogic.asksServer("))
        #expect(!send.contains("refreshNavigatorIndex("))
    }

    @Test("Окно сообщений читает части одним пакетом, а не запросом на сообщение")
    func batchedPartsWiring() throws {
        let bridge = try RepoRoot.sourceText("myCoder/Sources/Storage/DatabaseBridge+MessageParts.swift")
        #expect(bridge.contains("getMessagePartsLite(messageIds:"))
        #expect(!bridge.contains("getMessagePartsLite(messageId: record.id)"))
    }

    @Test("Обновление текста строки сравнивает экземпляр кэша, а не копию хранилища")
    func markdownUpdateAvoidsCopy() throws {
        let view = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/Components/SelectableMarkdownTextView.swift")
        #expect(view.contains("pathView.renderedAttributed !== attributed"))
        #expect(!view.contains("pathView.attributedString() != attributed"))
    }
}
