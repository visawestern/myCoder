import AppKit
import SwiftUI
import MyCoderCore
import MyCoderServices
import MyCoderUI

/// User-opened host for the existing passive settings controls. This is a
/// distinct executable, not a startup mode of the ordinary application.
@main
struct PassiveSettingsQAHost {
    @MainActor
    static func main() {
        let application = NSApplication.shared
        let delegate = PassiveSettingsQADelegate()
        _ = application.setActivationPolicy(.regular)
        application.delegate = delegate
        // NSApplication does not retain its delegate. Keep it alive
        // until this manually opened test window is closed.
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
private final class PassiveSettingsQADelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let fixture = NSHostingView(rootView: PassiveSettingsQASurface())
        let host = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        host.title = "myCoder — ручная проверка U02 (тест)"
        host.isReleasedWhenClosed = false
        host.isRestorable = false
        host.contentView = fixture
        host.center()
        window = host
        host.makeKeyAndOrderFront(nil)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// These are fictional values, not the settings of any real feature or user.
/// Explicit appearance and in-memory bindings only; no capture styles, so
/// the real switch, field, slider, range buttons and theme picker are used.
@MainActor
private struct PassiveSettingsQASurface: View {
    @State private var number = 4
    @State private var switchedOn = false
    @State private var codeFontSize = 13
    @State private var theme: AppTheme = .paper
    @State private var automaticTheme = true
    @State private var usageRange: UsageSettingsView.UsageRange = .last30

    private let appearance = PassiveRenderAppearance(theme: .paper, language: .russian)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "Проверка озвучивания настроек")
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(appearance.color(\.textPrimary))
            Text(verbatim: "Только вымышленные значения на время работы этого окна.")
                .font(.system(size: 13))
                .foregroundColor(appearance.color(\.textSecondary))

            SettingsToggleRow(
                title: "Проверочный переключатель",
                description: "Не изменяет рабочие настройки.",
                isOn: $switchedOn,
                appearance: appearance
            )
            SettingsNumberRow(
                title: "Проверочное число", value: $number, range: 3...5,
                appearance: appearance
            )

            SettingsRow(
                title: AppLocalization.string(.locCodeFontSize, language: .russian),
                description: "Не изменяет рабочие настройки.",
                appearance: appearance
            ) {
                SettingsCodeFontSizeSlider(
                    title: AppLocalization.string(.locCodeFontSize, language: .russian),
                    value: $codeFontSize,
                    appearance: appearance
                )
            }

            SettingsRow(
                title: appearance.text(.settingsAppThemeTitle),
                description: "Не изменяет рабочие настройки.",
                appearance: appearance
            ) {
                AppThemePickerDropdown(
                    title: automaticTheme ? appearance.text(.settingsAppThemeAuto) : theme.rawValue,
                    autoTitle: appearance.text(.settingsAppThemeAuto),
                    isAutomatic: automaticTheme, selectedTheme: theme,
                    onSelectAuto: { automaticTheme = true },
                    onSelectTheme: { selected in theme = selected; automaticTheme = false },
                    appearance: appearance
                )
            }
            HStack(spacing: 8) {
                Text(verbatim: appearance.text(.locTimeRange))
                    .foregroundColor(appearance.color(\.textMuted))
                ForEach(UsageSettingsView.UsageRange.allCases, id: \.self) { range in
                    SettingsSegmentButton(
                        title: appearance.text(range == .last7 ? .locLast7Days : .locLast30Days),
                        isSelected: usageRange == range, appearance: appearance
                    ) {
                        usageRange = range
                    }
                }
            }

            Divider()
            // Visual confirmation only: the manual spoken-label check must
            // navigate to the actual controls, not this summary.
            Text(verbatim: "Число: \(number) · Переключатель: \(switchedOn ? "включён" : "выключен")")
                .font(.system(size: 13))
                .foregroundColor(appearance.color(\.textSecondary))
                .accessibilityHidden(true)

            Spacer(minLength: 0)
        }
        .padding(24)
        .environment(\.interfaceFontScale, 1)
        .environment(\.colorScheme, .light)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(appearance.color(\.background))
    }
}
