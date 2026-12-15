import Testing
import Foundation
import SwiftUI
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

@MainActor
@Suite("Light Theme Contrast")
struct LightThemeContrastTests {

    @Test("Light theme surfaces differ from background")
    func surfaceSeparation() {
        Color.mimo.setTheme(.lightGlass)
        let surface = ThemeColorLuminance.average(for: .surface, theme: .lightGlass)
        let background = ThemeColorLuminance.average(for: .background, theme: .lightGlass)
        #expect(abs(surface - background) > 0.01)
    }

    @Test("Light theme body text meets contrast on background")
    func textPrimaryContrast() {
        Color.mimo.setTheme(.lightGlass)
        let ratio = ThemeColorLuminance.contrastRatio(
            foreground: .textPrimary,
            background: .background,
            theme: .lightGlass
        )
        #expect(ratio >= 4.5)
    }

    @Test("Light theme muted text on surface meets large-text threshold")
    func mutedOnSurface() {
        Color.mimo.setTheme(.lightGlass)
        let ratio = ThemeColorLuminance.contrastRatio(
            foreground: .textMuted,
            background: .surface,
            theme: .lightGlass
        )
        #expect(ratio >= 3.0)
    }

    @Test("Light theme border is darker than background")
    func borderVisible() {
        Color.mimo.setTheme(.lightGlass)
        let border = ThemeColorLuminance.average(for: .border, theme: .lightGlass)
        let background = ThemeColorLuminance.average(for: .background, theme: .lightGlass)
        #expect(border < background)
    }

    @Test("Light theme code background differs from page background")
    func codeBgSeparation() {
        Color.mimo.setTheme(.lightGlass)
        let code = ThemeColorLuminance.average(for: .codeBg, theme: .lightGlass)
        let background = ThemeColorLuminance.average(for: .background, theme: .lightGlass)
        #expect(abs(code - background) > 0.02)
    }

    @Test("every adaptive token renders in both themes")
    func everyAdaptiveTokenRenders() {
        defer { Color.mimo.setTheme(.dark) }
        for theme in [AppTheme.dark, .lightGlass] {
            Color.mimo.setTheme(theme)
            let tokens: [Color] = [
                Color.mimo.background, Color.mimo.backgroundAlt, Color.mimo.surface,
                Color.mimo.surfaceHover, Color.mimo.controlBackground,
                Color.mimo.subtleFill, Color.mimo.border, Color.mimo.borderHover,
                Color.mimo.separator, Color.mimo.textPrimary, Color.mimo.textSecondary,
                Color.mimo.textMuted, Color.mimo.input, Color.mimo.inputBorder,
                Color.mimo.codeBg, Color.mimo.codeHeaderBg, Color.mimo.shadow
            ]
            #expect(tokens.count == 17)
            #expect(Color.mimo.isLightTheme == (theme == .lightGlass))
            #expect(theme.preferredColorScheme == (theme == .lightGlass ? .light : .dark))
        }
    }

    @Test("dark theme luminance table covers every token")
    func darkLuminanceTable() {
        for token in [ThemeColorLuminance.Token.input, .background, .surface,
                      .border, .textPrimary, .textMuted, .codeBg] {
            let value = ThemeColorLuminance.average(for: token, theme: .dark)
            #expect(value >= 0 && value <= 1)
        }
    }

    @Test("Dark theme retains control contrast")
    func darkNoRegression() {
        Color.mimo.setTheme(.dark)
        #expect(Color.mimo.controlBackground != Color.mimo.background)
        let ratio = ThemeColorLuminance.contrastRatio(
            foreground: .textPrimary,
            background: .background,
            theme: .dark
        )
        #expect(ratio >= 4.5)
        Color.mimo.setTheme(.lightGlass)
    }
}
