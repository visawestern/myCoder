import Foundation
import CoreGraphics
import SwiftUI

package enum ChatPanelLayoutLogic {
    package static let emptyStateStackSpacing: CGFloat = 24

    /// - Input: число сообщений, флаг раскрытого браузер-PiP, есть ли конфигурация панели.
    /// - Output: true — показывать пустое состояние с логотипом и центрированным вводом.
    /// - What: пустой чат показывает логотип даже при залипшем флаге раскрытия PiP,
    ///   если самой web-панели нет (иначе экран остаётся пустым без причины).
    /// - Dependencies: нет.
    package static func shouldUseCenteredInput(
        messageCount: Int,
        browserPanelExpanded: Bool = false,
        hasBrowserPanelConfig: Bool = false
    ) -> Bool {
        guard messageCount == 0 else { return false }
        return !browserPanelExpanded || !hasBrowserPanelConfig
    }
}

package enum MyCoderLogoSpec {
    package static let markText = "myCoder code mark"
    package static let accentHex = "6EE7F2"

    package static var accentColor: Color {
        Color(red: 0.431, green: 0.906, blue: 0.949)
    }
}
