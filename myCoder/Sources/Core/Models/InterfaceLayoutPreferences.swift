/// Non-secret, application-wide layout dimensions.
package struct InterfaceLayoutPreferences: Equatable, Sendable {
    package static let sidebarDefaultWidth: Double = 260
    package static let sidebarMinWidth: Double = 200
    package static let sidebarMaxWidth: Double = 420
    package static let consoleDefaultWidth: Double = 380
    package static let consoleMinWidth: Double = 280
    package static let consoleMaxWidth: Double = 760
    package static let defaults = Self()

    package let sidebarWidth: Double
    package let chatConsoleWidth: Double

    /// - Input: optional proposed panel dimensions.
    /// - Output: a snapshot with finite dimensions inside the supported bounds.
    /// - What: defaults invalid or absent values and clamps finite values.
    /// - Dependencies: `Double.isFinite`, `Swift.min`, `Swift.max`.
    package init(sidebarWidth: Double? = nil, chatConsoleWidth: Double? = nil) {
        self.sidebarWidth = Self.width(sidebarWidth, fallback: Self.sidebarDefaultWidth,
                                       minimum: Self.sidebarMinWidth, maximum: Self.sidebarMaxWidth)
        self.chatConsoleWidth = Self.width(chatConsoleWidth, fallback: Self.consoleDefaultWidth,
                                           minimum: Self.consoleMinWidth, maximum: Self.consoleMaxWidth)
    }

    /// - Input: optional width, fallback and bounds.
    /// - Output: a finite, in-range width.
    /// - What: never returns NaN or infinity.
    /// - Dependencies: `Double.isFinite`, `Swift.min`, `Swift.max`.
    private static func width(_ value: Double?, fallback: Double, minimum: Double, maximum: Double) -> Double {
        guard let value, value.isFinite else { return fallback }
        return Swift.min(maximum, Swift.max(minimum, value))
    }
}

package enum InterfaceLayoutWidthField: Sendable {
    case sidebar
    case chatConsole
}
