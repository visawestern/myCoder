import AppKit
import SwiftUI

package enum TerminalFontResolver {

    /// - Input: `settings`.
    /// - Output: имя шрифта: override или унаследованный/дефолтный.
    /// - What: trim override и иначе берёт профиль Terminal.
    /// - Dependencies: `AppSettings`, `inheritedTerminalFontName`.
    package static func resolvedFontName(settings: AppSettings) -> String {
        let override = settings.terminalFont.trimmingCharacters(in: .whitespacesAndNewlines)
        if !override.isEmpty {
            return override
        }
        if settings.inheritTerminalProfile, let inherited = inheritedTerminalFontName() {
            return inherited
        }
        return NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).fontName
    }

    /// - Input: настройки и язык.
    /// - Output: подпись текущего шрифта для UI.
    /// - What: различает inherited и явный override.
    /// - Dependencies: `resolvedFontName`, `AppLocalization.string`.
    package static func displayLabel(settings: AppSettings, language: AppLanguage) -> String {
        let effective = resolvedFontName(settings: settings)
        let override = settings.terminalFont.trimmingCharacters(in: .whitespacesAndNewlines)
        if override.isEmpty && settings.inheritTerminalProfile {
            return String(format: AppLocalization.string(.settingsTerminalFontCurrentInherited, language: language), effective)
        }
        return String(format: AppLocalization.string(.settingsTerminalFontCurrentOverride, language: language), effective)
    }

    /// - Input: размер и настройки.
    /// - Output: NSFont по имени или системный fallback.
    /// - What: пробует именованный шрифт, иначе системный моноширинный.
    /// - Dependencies: `resolvedFontName`.
    package static func resolvedNSFont(size: CGFloat, settings: AppSettings) -> NSFont {
        let name = resolvedFontName(settings: settings)
        if let font = NSFont(name: name, size: size) {
            return font
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// - Input: размер и настройки.
    /// - Output: SwiftUI Font из NSFont.
    /// - What: оборачивает resolvedNSFont.
    /// - Dependencies: `resolvedNSFont`.
    package static func swiftUIFont(size: CGFloat, settings: AppSettings) -> Font {
        Font(resolvedNSFont(size: size, settings: settings))
    }

    /// - Input: нет.
    /// - Output: имя шрифта Terminal.app или nil.
    /// - What: читает com.apple.Terminal.plist и разбирает архив шрифта.
    /// - Dependencies: `unarchiveFont`, `FileManager`.
    package static func inheritedTerminalFontName() -> String? {
        let plistURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/com.apple.Terminal.plist")

        if let data = FileManager.default.contents(atPath: plistURL.path),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let defaultProfile = plist["Default Window Settings"] as? String,
           let windowSettings = plist["Window Settings"] as? [String: Any],
           let profile = windowSettings[defaultProfile] as? [String: Any],
           let fontData = profile["Font"] as? Data,
           let font = unarchiveFont(from: fontData) {
            return font.fontName
        }

        return NSFont.userFixedPitchFont(ofSize: 12)?.fontName
            ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular).fontName
    }

    /// - Input: архивные данные шрифта.
    /// - Output: NSFont или nil.
    /// - What: пробует современный NSKeyedUnarchiver, затем legacy-архив.
    /// - Dependencies: `NSKeyedUnarchiver`.
    private static func unarchiveFont(from data: Data) -> NSFont? {
        if let font = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSFont.self, from: data) {
            return font
        }
        // Terminal.app may store legacy NSFont archives.
        guard let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: data) else { return nil }
        defer { unarchiver.finishDecoding() }
        return unarchiver.decodeObject(forKey: "NSFont") as? NSFont
    }
}
