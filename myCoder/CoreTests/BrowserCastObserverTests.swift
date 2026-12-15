import Foundation
import Testing

@testable import MyCoderCore
import MyCoderTestSupport

/// Регрессия белого хромкаста (owner report 14.12): `SharedCastPanelHost`
/// не подписывался на `@Published frame` контроллера, и `BrowserCastView`
/// (representable) никогда не получал новые кадры.
struct BrowserCastObserverTests {

    @Test("Каст-вью обёрнут наблюдающей обёрткой")
    func castViewIsObserved() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/BrowserCastView.swift")
        #expect(source.contains("struct ObservedBrowserCastView"))
        #expect(source.contains("@ObservedObject package var screencast: ScreencastController"))
        #expect(source.contains("ObservedBrowserCastView(screencast: screencast, bridge: bridge)"))
    }

    @Test("Принудительная отправка: кнопка на карточке отложенной директивы")
    func forceSendButtonOnDeferredCard() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/Components/ExpectedTaskCard.swift")
        #expect(source.contains("onForceSend"))
        #expect(source.contains("expectedTaskForceSend"))
        #expect(source.contains("task.status == .deferred"))
    }

    @Test("Снимок по чатам: снапшот не смотрит в глобальный isLoading")
    func snapshotIsPerSession() throws {
        let source = try RepoRoot.sourceText(
            "myCoder/Sources/UILayer/Views/ChatPanelView+ExpectedTasks.swift")
        #expect(source.contains("streamingSessionIDs.contains(task.sessionID)"))
        #expect(!source.contains("isLoading: appState.isLoading"))
    }
}
