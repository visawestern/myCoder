import SwiftUI

package struct MiMoTextFieldStyle: TextFieldStyle {
    /// - Input: `configuration` — поле ввода.
    /// - Output: стилизованное поле.
    /// - What: задаёт шрифт, цвет и отступы.
    /// - Dependencies: `Color.mimo`, `interfaceFont`.
    package func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .interfaceFont(size: 13)
            .foregroundColor(Color.mimo.textPrimary)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(Color.mimo.input)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.mimo.inputBorder, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

extension View {
    /// - Input: нет.
    /// - Output: поле со стилем `MiMoTextFieldStyle`.
    /// - What: применяет стиль.
    /// - Dependencies: `MiMoTextFieldStyle`.
    package func zcodeTextFieldStyle() -> some View {
        textFieldStyle(MiMoTextFieldStyle())
    }
}

package struct SettingsMenuLabel<Content: View>: View {
    package let title: String
    package let accessibilityTitle: String
    private let appearance: PassiveRenderAppearance?
    @ViewBuilder package let menuContent: () -> Content

    /// - Input: visible current value, localized setting name, optional explicit fixture appearance.
    /// - Output: the existing menu with separate accessible name and value.
    /// - What: retain native menu actions and visual title; no extra persistence.
    /// - Dependencies: SwiftUI Menu and PassiveRenderAppearance.
    package init(title: String, accessibilityTitle: String,
                 appearance: PassiveRenderAppearance? = nil,
                 @ViewBuilder menuContent: @escaping () -> Content) {
        self.title = title
        self.accessibilityTitle = accessibilityTitle
        self.appearance = appearance
        self.menuContent = menuContent
    }
    
    package var body: some View {
        Menu {
            menuContent()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .interfaceFont(size: 13, weight: .medium)
                    .foregroundColor(appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(appearance?.color(\.controlBackground) ?? Color.mimo.controlBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(appearance?.color(\.border) ?? Color.mimo.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(Text(verbatim: accessibilityTitle))
        .accessibilityValue(Text(verbatim: title))
    }
}

/// Theme picker as an in-window popover dropdown (owner report 2026-12-07):
/// the system `Menu` lives in a separate tracking window and stayed floating
/// over the chat after Settings closed. A popover belongs to the sheet
/// hierarchy and disappears with it. «Auto» is always the first row.
///
/// - Input: current title, automatic flag, selected manual theme, the
///   localized «Auto» label and selection callbacks.
/// - Output: button + popover list (Auto, then every theme).
/// - What: selecting a row applies it and closes the popover.
/// - Dependencies: `AppTheme`, popover presentation.
package struct AppThemePickerDropdown: View {
    package let title: String
    package let autoTitle: String
    package let isAutomatic: Bool
    package let selectedTheme: AppTheme
    package let onSelectAuto: () -> Void
    package let onSelectTheme: (AppTheme) -> Void
    private let appearance: PassiveRenderAppearance?

    @State private var isOpen = false

    package init(title: String, autoTitle: String, isAutomatic: Bool, selectedTheme: AppTheme,
                 onSelectAuto: @escaping () -> Void, onSelectTheme: @escaping (AppTheme) -> Void,
                 appearance: PassiveRenderAppearance? = nil) {
        self.title = title
        self.autoTitle = autoTitle
        self.isAutomatic = isAutomatic
        self.selectedTheme = selectedTheme
        self.onSelectAuto = onSelectAuto
        self.onSelectTheme = onSelectTheme
        self.appearance = appearance
    }

    package var body: some View {
        Button(action: { isOpen.toggle() }) {
            HStack(spacing: 6) {
                Text(title)
                    .interfaceFont(size: 13, weight: .medium)
                    .foregroundColor(appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary)
                Image(systemName: "chevron.up.chevron.down")
                    .interfaceFont(size: 9)
                    .foregroundColor(appearance?.color(\.textMuted) ?? Color.mimo.textMuted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(appearance?.color(\.controlBackground) ?? Color.mimo.controlBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(appearance?.color(\.border) ?? Color.mimo.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(HandCursorButtonStyle())
        .accessibilityLabel(Text(verbatim: appearance?.text(.settingsAppThemeTitle)
                                           ?? L.t(AppLocalizationKey.settingsAppThemeTitle)))
        .accessibilityValue(Text(verbatim: title))
        .popover(isPresented: $isOpen) {
            dropdownContent
        }
    }

    private var dropdownContent: some View {
        VStack(alignment: .leading, spacing: 2) {
            SettingsThemeOptionButton(title: autoTitle, isSelected: isAutomatic, appearance: appearance) {
                onSelectAuto()
                isOpen = false
            }
            Divider()
            ForEach(AppTheme.allCases, id: \.self) { theme in
                SettingsThemeOptionButton(title: theme.rawValue,
                                          isSelected: !isAutomatic && theme == selectedTheme,
                                          appearance: appearance) {
                    onSelectTheme(theme)
                    isOpen = false
                }
            }
        }
        .padding(8)
        .frame(width: 200)
    }
}

/// One real theme option used by the ordinary picker and passive fixtures.
package struct SettingsThemeOptionButton: View {
    package let title: String
    package let isSelected: Bool
    private let appearance: PassiveRenderAppearance?
    private let captureSelection: PassiveSettingsSelectionCapture?
    private let action: () -> Void

    package init(title: String, isSelected: Bool, appearance: PassiveRenderAppearance? = nil,
                 captureSelection: PassiveSettingsSelectionCapture? = nil, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.appearance = appearance
        if case .some = appearance {
            self.captureSelection = captureSelection
        } else {
            self.captureSelection = nil
        }
        self.action = action
    }

    package var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .interfaceFont(size: 13)
                    .foregroundColor(appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary)
                Spacer()
                if isSelected {
                    Image(systemName: "checkmark")
                        .interfaceFont(size: 11)
                        .foregroundColor(appearance?.color(\.brand) ?? Color.mimo.brand)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(isSelected ? (appearance?.color(\.brand) ?? Color.mimo.brand).opacity(0.1) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .modifier(SettingsSelectionButtonStyle(selected: isSelected, capture: captureSelection))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Premium empty state for settings cards: soft icon badge, title, hint and
/// an optional call-to-action, centered inside the card.
package struct SettingsCardEmptyState: View {
    package let icon: String
    package let title: String
    package let hint: String
    package var actionTitle: String? = nil
    package var action: (() -> Void)? = nil

    package var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(Color.mimo.brand.opacity(0.12))
                    .frame(width: 44, height: 44)
                Image(systemName: icon)
                    .interfaceFont(size: 17)
                    .foregroundColor(Color.mimo.brand)
            }

            Text(title)
                .interfaceFont(size: 13, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)

            Text(hint)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .interfaceFont(size: 12, weight: .medium)
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.mimo.brand)
                        .clipShape(Capsule())
                }
                .buttonStyle(HandCursorButtonStyle())
                .padding(.top, 2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Stretches a settings card to fill the row height so side-by-side cards
    /// stay equal-height with no dead gaps.
    /// - Input: нет
    /// - Output: some View
    /// - What: Stretches a settings card to fill the row height so side-by-side cards stay equal-height with no dead gaps.
    /// - Dependencies: `View`
    package func settingsCardFrame() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

package struct SettingsSegmentButton: View {
    package let title: String
    package let isSelected: Bool
    package let action: () -> Void
    private let appearance: PassiveRenderAppearance?
    private let captureSelection: PassiveSettingsSelectionCapture?

    package init(title: String, isSelected: Bool, appearance: PassiveRenderAppearance? = nil,
                 captureSelection: PassiveSettingsSelectionCapture? = nil, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.appearance = appearance
        if case .some = appearance {
            self.captureSelection = captureSelection
        } else {
            self.captureSelection = nil
        }
        self.action = action
    }
    
    package var body: some View {
        Button(action: action) {
            Text(title)
                .interfaceFont(size: 12, weight: isSelected ? .semibold : .regular)
                .foregroundColor(isSelected ? (appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary)
                                            : (appearance?.color(\.textSecondary) ?? Color.mimo.textSecondary))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? (appearance?.color(\.controlBackground) ?? Color.mimo.controlBackground) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(isSelected ? (appearance?.color(\.border) ?? Color.mimo.border) : Color.clear, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .modifier(SettingsSelectionButtonStyle(selected: isSelected, capture: captureSelection))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Test-only capture of an actual mounted action and its presented selection.
package typealias PassiveSettingsSelectionCapture = @MainActor (PrimitiveButtonStyleConfiguration, Bool) -> Void

package struct PassiveSettingsSelectionCaptureStyle: PrimitiveButtonStyle {
    let selected: Bool
    let capture: PassiveSettingsSelectionCapture

    package init(selected: Bool, capture: @escaping PassiveSettingsSelectionCapture) {
        self.selected = selected
        self.capture = capture
    }

    /// - Input: the actual mounted button configuration.
    /// - Output: its label and passive selection/action capture callbacks.
    /// - What: observes mounting and selection changes without triggering the action.
    /// - Dependencies: SwiftUI PrimitiveButtonStyle.Configuration.
    package func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onAppear { capture(configuration, selected) }
            .onChange(of: selected) { _, updated in capture(configuration, updated) }
    }
}

/// Default remains the exact production hand-cursor button style. Only a
/// leaf constructed with explicit passive appearance can supply capture.
private struct SettingsSelectionButtonStyle: ViewModifier {
    let selected: Bool
    let capture: PassiveSettingsSelectionCapture?

    /// - Input: the real selector button and optional passive capture.
    /// - Output: the production or explicitly supplied fixture button style.
    /// - What: retains the usual hand-cursor behavior outside a passive fixture.
    /// - Dependencies: HandCursorButtonStyle and PassiveSettingsSelectionCaptureStyle.
    @ViewBuilder
    func body(content: Content) -> some View {
        if let capture {
            content.buttonStyle(PassiveSettingsSelectionCaptureStyle(selected: selected, capture: capture))
        } else {
            content.buttonStyle(HandCursorButtonStyle())
        }
    }
}

/// Production code font slider, preserving its integral binding and range.
package struct SettingsCodeFontSizeSlider: View {
    private let title: String
    @Binding private var value: Int
    private let appearance: PassiveRenderAppearance?

    /// - Input: localized title, font size binding, optional fixture appearance.
    /// - Output: editable slider and numeric readout.
    /// - What: retains the 8...24 range and exposes actual integer to accessibility.
    /// - Dependencies: SwiftUI Slider and PassiveRenderAppearance.
    package init(title: String, value: Binding<Int>, appearance: PassiveRenderAppearance? = nil) {
        self.title = title
        self._value = value
        self.appearance = appearance
    }

    package var body: some View {
        HStack {
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0) }),
                   in: 8...24, step: 1)
                .accessibilityLabel(Text(verbatim: title))
                .accessibilityValue(Text(verbatim: String(value)))
            Text("\(value)")
                .interfaceFont(size: 12, design: .monospaced)
                .foregroundColor(appearance?.color(\.textMuted) ?? Color.mimo.textMuted)
                .frame(width: 30)
                .accessibilityHidden(true)
        }
    }
}
