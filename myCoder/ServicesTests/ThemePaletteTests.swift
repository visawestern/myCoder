import Testing
import SwiftUI
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Каждая тема — читаемая и различимая: те же правила, что раньше проверялись
/// только для светлой темы, теперь обязательны для всех.
@MainActor
@Suite("Темы оформления: контраст и различимость")
struct ThemePaletteTests {
    @Test("сохранённые значения существующих тем не изменились")
    func persistedRawValuesStable() {
        #expect(AppTheme(rawValue: "Dark") == .dark)
        #expect(AppTheme(rawValue: "Sci-Fi Light") == .lightGlass)
        #expect(Set(AppTheme.allCases.map(\.rawValue)).count == AppTheme.allCases.count)
    }

    @Test("основной текст на фоне: контраст ≥ 7 (WCAG AAA)", arguments: AppTheme.allCases)
    func primaryText(theme: AppTheme) {
        let ratio = ThemeColorLuminance.contrastRatio(foreground: .textPrimary, background: .background, theme: theme)
        #expect(ratio >= 7, "\(theme.rawValue): \(ratio)")
    }

    @Test("приглушённый текст на поверхности: контраст ≥ 3", arguments: AppTheme.allCases)
    func mutedText(theme: AppTheme) {
        let ratio = ThemeColorLuminance.contrastRatio(foreground: .textMuted, background: .surface, theme: theme)
        #expect(ratio >= 3, "\(theme.rawValue): \(ratio)")
    }

    @Test("мелкие описания в настройках на поверхности карточки: контраст ≥ 4.5", arguments: AppTheme.allCases)
    func smallSettingsDescription(theme: AppTheme) {
        let ratio = ThemeColorLuminance.contrastRatio(
            foreground: .settingsDescription, background: .surface, theme: theme
        )
        #expect(ratio >= 4.5, "\(theme.rawValue): \(ratio)")
    }

    @Test("поверхность, рамка и код отличаются от фона", arguments: AppTheme.allCases)
    func separation(theme: AppTheme) {
        let background = ThemeColorLuminance.average(for: .background, theme: theme)
        #expect(abs(ThemeColorLuminance.average(for: .surface, theme: theme) - background) > 0.005)
        #expect(abs(ThemeColorLuminance.average(for: .border, theme: theme) - background) > 0.01)
        let palette = ThemePalette.palette(for: theme)
        #expect(palette.controlBackground != palette.background)
    }

    @Test("светлая/тёмная схема совпадает с яркостью фона", arguments: AppTheme.allCases)
    func schemeMatchesLuminance(theme: AppTheme) {
        let background = ThemeColorLuminance.average(for: .background, theme: theme)
        #expect(theme.isLight == (background > 0.5))
        #expect(theme.preferredColorScheme == (theme.isLight ? .light : .dark))
    }

    @Test("смена темы меняет токены и акцент")
    func switchingThemeChangesTokens() {
        let originalTheme = Color.mimo.appThemeNow
        defer { Color.mimo.setTheme(originalTheme) }
        Color.mimo.setTheme(.dark)
        let darkBackground = Color.mimo.background
        let darkBrand = Color.mimo.brand
        Color.mimo.setTheme(.circuit)
        #expect(Color.mimo.background != darkBackground)
        #expect(Color.mimo.brand != darkBrand)
        #expect(Color.mimo.inputBorderFocused == Color.mimo.brand)
        Color.mimo.setTheme(.paper)
        #expect(Color.mimo.isLightTheme)
    }
}

private func != (lhs: ThemeRGB, rhs: ThemeRGB) -> Bool {
    lhs.0 != rhs.0 || lhs.1 != rhs.1 || lhs.2 != rhs.2
}
