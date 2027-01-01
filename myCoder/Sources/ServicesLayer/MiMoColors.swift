import SwiftUI
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Темы оформления. `rawValue` хранится в UserDefaults (`com.mycoder.theme`),
/// поэтому значения существующих тем («Dark», «Sci-Fi Light») не меняются.
package enum AppTheme: String, CaseIterable, Sendable {
    case dark = "Dark"
    case lightGlass = "Sci-Fi Light"
    case midnight = "Midnight"
    case graphite = "Graphite"
    case circuit = "Circuit"
    case paper = "Paper"

    package var isLight: Bool { ThemePalette.palette(for: self).isLight }

    package var preferredColorScheme: ColorScheme { isLight ? .light : .dark }
}

/// RGB-компоненты (0…1) одного цвета палитры.
package typealias ThemeRGB = (Double, Double, Double)

/// Полный набор токенов одной темы. Значения хранятся как RGB, чтобы те же
/// числа проверялись тестами контраста (`ThemeColorLuminance`).
package struct ThemePalette: Sendable {
    package let isLight: Bool
    package let background: ThemeRGB
    package let backgroundAlt: ThemeRGB
    package let surface: ThemeRGB
    package let surfaceHover: ThemeRGB
    package let controlBackground: ThemeRGB
    package let subtleFill: ThemeRGB
    package let border: ThemeRGB
    package let borderHover: ThemeRGB
    package let separator: ThemeRGB
    package let textPrimary: ThemeRGB
    package let textSecondary: ThemeRGB
    package let textMuted: ThemeRGB
    package let input: ThemeRGB
    package let inputBorder: ThemeRGB
    package let codeBg: ThemeRGB
    package let codeHeaderBg: ThemeRGB
    /// Акцент темы: выделения, фокус ввода, активные элементы.
    package let brand: ThemeRGB
    package let brandDim: ThemeRGB

    package init(isLight: Bool, background: ThemeRGB, backgroundAlt: ThemeRGB, surface: ThemeRGB, surfaceHover: ThemeRGB, controlBackground: ThemeRGB, subtleFill: ThemeRGB, border: ThemeRGB, borderHover: ThemeRGB, separator: ThemeRGB, textPrimary: ThemeRGB, textSecondary: ThemeRGB, textMuted: ThemeRGB, input: ThemeRGB, inputBorder: ThemeRGB, codeBg: ThemeRGB, codeHeaderBg: ThemeRGB, brand: ThemeRGB, brandDim: ThemeRGB) {
        self.isLight = isLight
        self.background = background
        self.backgroundAlt = backgroundAlt
        self.surface = surface
        self.surfaceHover = surfaceHover
        self.controlBackground = controlBackground
        self.subtleFill = subtleFill
        self.border = border
        self.borderHover = borderHover
        self.separator = separator
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textMuted = textMuted
        self.input = input
        self.inputBorder = inputBorder
        self.codeBg = codeBg
        self.codeHeaderBg = codeHeaderBg
        self.brand = brand
        self.brandDim = brandDim
    }

    /// Возвращает палитру цветов для темы.
    ///
    /// - Input: `theme` — тема оформления `AppTheme`.
    /// - Output: `ThemePalette` темы.
    /// - What: `switch` по теме выбирает статическую палитру (dark, lightGlass, midnight, graphite и остальные).
    /// - Dependencies: `AppTheme`.
    package static func palette(for theme: AppTheme) -> ThemePalette {
        switch theme {
        case .dark: return dark
        case .lightGlass: return lightGlass
        case .midnight: return midnight
        case .graphite: return graphite
        case .circuit: return circuit
        case .paper: return paper
        }
    }

    /// - Input: current appearance.
    /// - Output: foreground RGB for small descriptions on settings cards.
    /// - What: raises contrast only for the two palettes where muted text falls below 4.5:1.
    /// - Dependencies: `palette(for:)`, `AppTheme`.
    package static func settingsDescription(for theme: AppTheme) -> ThemeRGB {
        let palette = palette(for: theme)
        switch theme {
        case .dark, .graphite: return palette.textSecondary
        default: return palette.textMuted
        }
    }

    package static let dark = ThemePalette(
        isLight: false,
        background: (0.051, 0.067, 0.09), backgroundAlt: (0.086, 0.106, 0.133),
        surface: (0.129, 0.153, 0.176), surfaceHover: (0.188, 0.212, 0.239),
        controlBackground: (0.106, 0.125, 0.149), subtleFill: (0.106, 0.125, 0.149),
        border: (0.188, 0.212, 0.239), borderHover: (0.282, 0.306, 0.345), separator: (0.22, 0.25, 0.30),
        textPrimary: (0.902, 0.933, 0.953), textSecondary: (0.545, 0.58, 0.62), textMuted: (0.431, 0.463, 0.506),
        input: (0.051, 0.067, 0.09), inputBorder: (0.188, 0.212, 0.239),
        codeBg: (0.051, 0.067, 0.09), codeHeaderBg: (0.07, 0.085, 0.11),
        brand: (0.486, 0.227, 0.929), brandDim: (0.427, 0.157, 0.851))

    package static let lightGlass = ThemePalette(
        isLight: true,
        background: (0.96, 0.98, 1.0), backgroundAlt: (0.92, 0.95, 0.99),
        surface: (0.99, 0.995, 1.0), surfaceHover: (0.94, 0.96, 0.99),
        controlBackground: (0.97, 0.98, 1.0), subtleFill: (0.90, 0.93, 0.97),
        border: (0.62, 0.74, 0.88), borderHover: (0.52, 0.66, 0.84), separator: (0.68, 0.78, 0.90),
        textPrimary: (0.06, 0.10, 0.18), textSecondary: (0.18, 0.28, 0.42), textMuted: (0.28, 0.38, 0.52),
        input: (0.955, 0.975, 0.995), inputBorder: (0.58, 0.70, 0.86),
        codeBg: (0.88, 0.91, 0.96), codeHeaderBg: (0.82, 0.86, 0.92),
        brand: (0.486, 0.227, 0.929), brandDim: (0.427, 0.157, 0.851))

    /// Глубокий индиго с фиолетовым акцентом.
    package static let midnight = ThemePalette(
        isLight: false,
        background: (0.043, 0.047, 0.106), backgroundAlt: (0.067, 0.071, 0.15),
        surface: (0.11, 0.114, 0.22), surfaceHover: (0.16, 0.165, 0.29),
        controlBackground: (0.08, 0.086, 0.17), subtleFill: (0.08, 0.086, 0.17),
        border: (0.20, 0.21, 0.34), borderHover: (0.29, 0.30, 0.46), separator: (0.22, 0.23, 0.37),
        textPrimary: (0.92, 0.93, 0.98), textSecondary: (0.64, 0.66, 0.82), textMuted: (0.52, 0.54, 0.70),
        input: (0.043, 0.047, 0.106), inputBorder: (0.20, 0.21, 0.34),
        codeBg: (0.06, 0.065, 0.13), codeHeaderBg: (0.08, 0.085, 0.17),
        brand: (0.55, 0.45, 1.0), brandDim: (0.47, 0.38, 0.92))

    /// Нейтральный графит с янтарным акцентом.
    package static let graphite = ThemePalette(
        isLight: false,
        background: (0.075, 0.075, 0.08), backgroundAlt: (0.10, 0.10, 0.105),
        surface: (0.145, 0.145, 0.15), surfaceHover: (0.20, 0.20, 0.205),
        controlBackground: (0.11, 0.11, 0.115), subtleFill: (0.11, 0.11, 0.115),
        border: (0.22, 0.22, 0.23), borderHover: (0.32, 0.32, 0.33), separator: (0.25, 0.25, 0.26),
        textPrimary: (0.93, 0.93, 0.93), textSecondary: (0.64, 0.64, 0.66), textMuted: (0.52, 0.52, 0.54),
        input: (0.075, 0.075, 0.08), inputBorder: (0.22, 0.22, 0.23),
        codeBg: (0.06, 0.06, 0.065), codeHeaderBg: (0.09, 0.09, 0.095),
        brand: (0.96, 0.62, 0.26), brandDim: (0.88, 0.54, 0.18))

    /// Тёмный изумруд печатной платы — в стиле логотипа, бирюзовый акцент.
    package static let circuit = ThemePalette(
        isLight: false,
        background: (0.016, 0.078, 0.059), backgroundAlt: (0.025, 0.10, 0.08),
        surface: (0.05, 0.14, 0.115), surfaceHover: (0.08, 0.19, 0.16),
        controlBackground: (0.035, 0.11, 0.09), subtleFill: (0.035, 0.11, 0.09),
        border: (0.10, 0.24, 0.20), borderHover: (0.15, 0.34, 0.29), separator: (0.12, 0.27, 0.23),
        textPrimary: (0.90, 0.98, 0.96), textSecondary: (0.60, 0.78, 0.74), textMuted: (0.47, 0.64, 0.60),
        input: (0.016, 0.078, 0.059), inputBorder: (0.10, 0.24, 0.20),
        codeBg: (0.02, 0.07, 0.055), codeHeaderBg: (0.03, 0.09, 0.075),
        brand: (0.431, 0.906, 0.949), brandDim: (0.204, 0.827, 0.60))

    /// Тёплая светлая «бумага» с терракотовым акцентом.
    package static let paper = ThemePalette(
        isLight: true,
        background: (0.98, 0.97, 0.94), backgroundAlt: (0.95, 0.93, 0.89),
        surface: (1.0, 0.995, 0.98), surfaceHover: (0.94, 0.92, 0.88),
        controlBackground: (0.97, 0.955, 0.925), subtleFill: (0.92, 0.90, 0.86),
        border: (0.80, 0.76, 0.68), borderHover: (0.70, 0.65, 0.56), separator: (0.84, 0.80, 0.73),
        textPrimary: (0.13, 0.11, 0.09), textSecondary: (0.33, 0.29, 0.24), textMuted: (0.42, 0.38, 0.32),
        input: (0.995, 0.99, 0.975), inputBorder: (0.78, 0.73, 0.64),
        codeBg: (0.93, 0.91, 0.86), codeHeaderBg: (0.89, 0.86, 0.80),
        brand: (0.80, 0.33, 0.16), brandDim: (0.70, 0.27, 0.12))
}

private extension Color {
    init(_ rgb: ThemeRGB) { self.init(red: rgb.0, green: rgb.1, blue: rgb.2) }
}

/// Lazy initial palette ownership: a caller-provided palette wins before the
/// first read, rather than evaluating a fallback merely to overwrite it.
package final class InitialThemePaletteOwner: Sendable {
    private let selected = Mutex<AppTheme?>(nil)
    private let initial: @Sendable () -> AppTheme

    /// - Input: existing fallback used only if nothing has set a palette.
    /// - Output: an unseeded owner without reading preferences.
    /// - What: retain the lazy source without invoking it.
    /// - Dependencies: Mutex and the injected initial value.
    package init(initial: @escaping @Sendable () -> AppTheme) {
        self.initial = initial
    }

    /// - Input: explicit palette from the appearance owner.
    /// - Output: no value.
    /// - What: seed or change the palette without evaluating the fallback.
    /// - Dependencies: Mutex.
    package func set(_ theme: AppTheme) {
        selected.withLock { $0 = theme }
    }

    /// The first unseeded read retains the same existing persisted fallback.
    package var value: AppTheme {
        selected.withLock { selected in
            if let existing = selected { return existing }
            let startingValue = initial()
            selected = startingValue
            return startingValue
        }
    }
}

/// Design tokens. Значения берутся из палитры текущей темы (`ThemePalette`).
/// Contract: text tokens must meet contrast tests in `LightThemeContrastTests`
/// and `ThemePaletteTests` for EVERY theme.
extension Color {
    package struct mimo {
        private static let currentTheme = InitialThemePaletteOwner {
            let raw = UserDefaults.standard.string(forKey: "com.mycoder.theme") ?? ""
            return AppTheme(rawValue: raw) ?? .dark
        }

        /// Запоминает текущую тему для токенов `Color.mimo`.
        ///
        /// - Input: `theme` — выбранная тема.
        /// - Output: нет.
        /// - What: updates the palette; the process appearance owner persists the selection.
        /// - Dependencies: currentTheme.
        package static func setTheme(_ theme: AppTheme) {
            currentTheme.set(theme)
        }

        /// Текущая тема активной палитры `Color.mimo`.
        ///
        /// - Input: нет.
        /// - Output: тема, которую палитра реально использует сейчас.
        /// - What: геттер поверх `currentTheme` для самолечения авто-темы.
        /// - Dependencies: нет.
        package static var appThemeNow: AppTheme { currentTheme.value }

        private static var p: ThemePalette { ThemePalette.palette(for: appThemeNow) }
        package static var isLightTheme: Bool { p.isLight }

        package static var background: Color { Color(p.background) }
        package static var backgroundAlt: Color { Color(p.backgroundAlt) }
        package static var surface: Color { Color(p.surface) }
        package static var surfaceHover: Color { Color(p.surfaceHover) }
        package static var controlBackground: Color { Color(p.controlBackground) }
        package static var subtleFill: Color { Color(p.subtleFill) }

        // Border
        package static var border: Color { Color(p.border) }
        package static var borderHover: Color { Color(p.borderHover) }
        package static var separator: Color { Color(p.separator) }

        // Brand — акцент текущей темы.
        package static var brand: Color { Color(p.brand) }
        package static var brandDim: Color { Color(p.brandDim) }

        // Accent - vibrant sci-fi colors
        package static let cyan = Color(red: 0.0, green: 0.72, blue: 0.88)
        package static let violet = Color(red: 0.45, green: 0.38, blue: 0.95)
        package static let mint = Color(red: 0.20, green: 0.82, blue: 0.72)

        // Thinking / reasoning appears in the purple "thinking" tone.
        package static let thinking = violet

        // Clickable inline links.
        package static let link = Color(red: 0.20, green: 0.55, blue: 0.95)

        // Text
        package static var textPrimary: Color { Color(p.textPrimary) }
        package static var textSecondary: Color { Color(p.textSecondary) }
        package static var textMuted: Color { Color(p.textMuted) }
        package static var settingsDescription: Color { Color(ThemePalette.settingsDescription(for: appThemeNow)) }

        // Status
        package static let success = Color(red: 0.20, green: 0.82, blue: 0.72)
        package static let warning = Color(red: 0.95, green: 0.55, blue: 0.25)
        package static let error = Color(red: 0.95, green: 0.35, blue: 0.55)
        /// Red used by the destructive-command approval card. Distinct from
        /// `error` (pink) so the card reads as a hard stop, not a status.
        package static let danger = Color(red: 0.86, green: 0.12, blue: 0.12)

        // Input
        package static var input: Color { Color(p.input) }
        package static var inputBorder: Color { Color(p.inputBorder) }
        package static var inputBorderFocused: Color { Color(p.brand) }

        // Code
        package static var codeBg: Color { Color(p.codeBg) }
        package static var codeHeaderBg: Color { Color(p.codeHeaderBg) }

        package static var shadow: Color {
            p.isLight ? Color.black.opacity(0.12) : Color.black.opacity(0.2)
        }
    }
}

package enum ThemeColorLuminance {
    package enum Token {
        case input
        case background
        case surface
        case border
        case textPrimary
        case textMuted
        case settingsDescription
        case codeBg
    }

    /// Считает относительную яркость токена темы (WCAG).
    ///
    /// - Input: `token` — токен цвета; `theme` — тема.
    /// - Output: относительная яркость 0...1.
    /// - What: берёт RGB токена и передаёт в `relativeLuminance`.
    /// - Dependencies: `rgbComponents`, `relativeLuminance`.
    package static func average(for token: Token, theme: AppTheme) -> Double {
        let rgb = rgbComponents(for: token, theme: theme)
        return relativeLuminance(r: rgb.0, g: rgb.1, b: rgb.2)
    }

    /// Считает контраст двух токенов по формуле WCAG.
    ///
    /// - Input: `foreground`, `background` — токены; `theme` — тема.
    /// - Output: коэффициент контраста (от 1 и выше).
    /// - What: `(L_светлее + 0.05) / (L_темнее + 0.05)`; используется в тестах контраста тем.
    /// - Dependencies: `average(for:theme:)`.
    package static func contrastRatio(foreground: Token, background: Token, theme: AppTheme) -> Double {
        let fg = average(for: foreground, theme: theme)
        let bg = average(for: background, theme: theme)
        let lighter = max(fg, bg)
        let darker = min(fg, bg)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Возвращает RGB токена в палитре темы.
    ///
    /// - Input: `token` — токен; `theme` — тема.
    /// - Output: кортеж (r, g, b) в 0...1.
    /// - What: `switch` по токену выбирает поле палитры.
    /// - Dependencies: `ThemePalette.palette(for:)`.
    private static func rgbComponents(for token: Token, theme: AppTheme) -> (Double, Double, Double) {
        let p = ThemePalette.palette(for: theme)
        switch token {
        case .input: return p.input
        case .background: return p.background
        case .surface: return p.surface
        case .border: return p.border
        case .textPrimary: return p.textPrimary
        case .textMuted: return p.textMuted
        case .settingsDescription: return ThemePalette.settingsDescription(for: theme)
        case .codeBg: return p.codeBg
        }
    }

    /// Считает относительную яркость sRGB по WCAG.
    ///
    /// - Input: `r`, `g`, `b` — компоненты 0...1.
    /// - Output: яркость 0...1.
    /// - What: линеаризует каналы и суммирует с весами 0.2126/0.7152/0.0722.
    /// - Dependencies: вложенная `channel`.
    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        /// Линеаризует один sRGB-канал.
        ///
        /// - Input: `value` — компонент 0...1.
        /// - Output: линейное значение канала.
        /// - What: до порога 0.03928 делит на 12.92, иначе применяет степень 2.4.
        /// - Dependencies: нет.
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
    }
}
