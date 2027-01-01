import SwiftUI
import MyCoderCore
import MyCoderServices

/// Explicit, immutable appearance for a standalone passive view. Instances
/// have no preference loading, persistence, app-global theme or language.
package struct PassiveRenderAppearance: Equatable {
    package let theme: AppTheme
    package let language: AppLanguage

    package init(theme: AppTheme, language: AppLanguage) {
        self.theme = theme
        self.language = language
    }

    /// - Input: one RGB token of the explicitly chosen palette.
    /// - Output: the same design-token color as the live application.
    /// - What: resolves a static palette without reading Color.mimo's current theme.
    /// - Dependencies: ThemePalette.palette(for:).
    package func color(_ token: KeyPath<ThemePalette, ThemeRGB>) -> Color {
        let (red, green, blue) = ThemePalette.palette(for: theme)[keyPath: token]
        return Color(red: red, green: green, blue: blue)
    }

    /// - Input: canonical translation key.
    /// - Output: a label in the explicitly chosen language.
    /// - What: resolves the app's own translation, not the current global language.
    /// - Dependencies: LocalizationRuntime.t(_:language:).
    package func text(_ key: AppLocalizationKey) -> String {
        text(key.rawValue)
    }

    /// - Input: existing localization key or legacy English label.
    /// - Output: its translation in the explicitly chosen language.
    /// - What: resolves with an explicit language argument.
    /// - Dependencies: LocalizationRuntime.t(_:language:).
    package func text(_ key: String) -> String {
        LocalizationRuntime.t(key, language: language)
    }
}
