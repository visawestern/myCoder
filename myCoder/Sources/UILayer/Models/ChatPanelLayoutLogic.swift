import Foundation
import CoreGraphics

package enum ChatPanelLayoutLogic {
    package static let emptyStateStackSpacing: CGFloat = 24

    /// The sidebar cast does not replace an empty chat. Only the open panel does.
    /// - Input: chat state
    /// - Output: centered composer flag
    /// - What: Choose the empty chat layout.
    /// - Dependencies: chat visibility
    package static func shouldUseCenteredInput(
        messageCount: Int,
        hasBrowserPanelConfig: Bool = false
    ) -> Bool {
        messageCount == 0 && !hasBrowserPanelConfig
    }
}

package enum MyCoderLogoSpec {
    package static let markText = "myCoder code mark"
    package static let accentHex = "6EE7F2"
}
