import Testing
import Foundation
@testable import myCoder
import MyCoderTestSupport

/// Скорость открытия чата (owner 2026-12-12: «глюки по долгой загрузке
/// чата и сообщений»).
@Suite("Чат — скорость открытия и загрузки")
struct ChatLoadSpeedTests {

    @Test("Навигатор не загружается повторно вручную при открытии чата")
    func openingDoesNotRefreshNavigatorTwice() throws {
        let history = try RepoRoot.sourceText("myCoder/Sources/UILayer/Views/ChatPanelView+OpenHistory.swift")
        #expect(!history.contains("refreshNavigatorIndex("))
    }
}
