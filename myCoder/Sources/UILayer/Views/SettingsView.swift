import SwiftUI

package struct SettingsView: View {
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar()
            
            Divider()
            
            SettingsContent()
        }
        .frame(minWidth: 800, minHeight: 600)
        .background(Color.mimo.background)
        .preferredColorScheme(appState.appTheme.preferredColorScheme)
    }
}

package struct SettingsSidebar: View {
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: { appState.showSettings = false }) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.left")
                        .interfaceFont(size: 12)
                    Text(AppLocalization.string(.settingsBackToWorkspace, language: appState.appLanguage))
                        .interfaceFont(size: 13)
                }
                .foregroundColor(Color.mimo.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .buttonStyle(HandCursorButtonStyle())
            
            Divider()
            
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(SettingsTab.visibleCases) { tab in
                        SettingsTabRow(tab: tab)
                    }
                }
                .padding(.vertical, 8)
            }
            
            Spacer()
        }
        .frame(width: 220)
        .background(Color.mimo.backgroundAlt)
    }
}

package struct SettingsTabRow: View {
    package let tab: SettingsTab
    @EnvironmentObject package var appState: AppState
    
    package var isSelected: Bool { appState.settingsTab == tab }
    
    package var body: some View {
        Button(action: { appState.settingsTab = tab }) {
            HStack(spacing: 10) {
                Image(systemName: tab.icon)
                    .interfaceFont(size: 14)
                    .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textMuted)
                    .frame(width: 20)
                
                Text(AppLocalization.settingsTabName(tab, language: appState.appLanguage))
                    .interfaceFont(size: 13)
                    .foregroundColor(isSelected ? Color.mimo.textPrimary : Color.mimo.textSecondary)
                
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(isSelected ? Color.mimo.surface : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(HandCursorButtonStyle())
        .padding(.horizontal, 8)
    }
}

package struct SettingsContent: View {
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    switch appState.settingsTab {
                    case .general:
                        GeneralSettingsView()
                    case .codePreview:
                        CodePreviewSettingsView()
                    case .modelSettings, .providers:
                        // Unified Providers tab (plan Раздел 1): model/provider
                        // selection columns + provider management + local providers.
                        UnifiedProvidersView(availableWidth: max(0, geometry.size.width - 64))
                    case .skills:
                        SkillsSettingsView()
                    case .mcpServers:
                        MCPServersSettingsView()
                    case .lspServers:
                        LSPServersSettingsView()
                    case .plugins:
                        PluginsSettingsView()
                    case .commands:
                        CommandsSettingsView()
                    case .indexing, .agent:
                        if let pane = ContextConfigurationPane.forTab(appState.settingsTab) {
                            switch pane {
                            case .indexing: IndexingSettingsView()
                            case .agent(let rows): AgentSettingsView(modeRows: rows)
                            }
                        }
                    case .storage:
                        StorageSettingsView()
                    case .usage:
                        UsageSettingsView()
                    }
                }
                .padding(32)
            }
        }
    }
}

// MARK: - Shared UI Components

package struct SettingsCard<Content: View>: View {
    @ViewBuilder package let content: Content
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .padding(16)
        .background(Color.mimo.surface)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.mimo.border, lineWidth: Color.mimo.isLightTheme ? 1 : 0)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

package struct SettingsRow<Trailing: View>: View {
    package let title: String
    package let description: String
    @ViewBuilder package let trailing: Trailing
    private let appearance: PassiveRenderAppearance?

    package init(title: String, description: String, appearance: PassiveRenderAppearance? = nil,
                 @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.description = description
        self.appearance = appearance
        self.trailing = trailing()
    }

    private var titleColor: Color {
        appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary
    }

    private var descriptionColor: Color {
        guard let appearance else { return Color.mimo.settingsDescription }
        let (red, green, blue) = ThemePalette.settingsDescription(for: appearance.theme)
        return Color(red: red, green: green, blue: blue)
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .interfaceFont(size: 14, weight: .medium)
                        .foregroundColor(titleColor)
                    Text(description)
                        .interfaceFont(size: 12)
                        .foregroundColor(descriptionColor)
                }
                
                Spacer()
                
                trailing
            }
        }
        .padding(.vertical, 12)
        
        Divider()
    }
}

package struct SettingsToggleRow: View {
    package let title: String
    package let description: String
    @Binding package var isOn: Bool
    private let appearance: PassiveRenderAppearance?

    package init(title: String, description: String, isOn: Binding<Bool>,
                 appearance: PassiveRenderAppearance? = nil) {
        self.title = title
        self.description = description
        self._isOn = isOn
        self.appearance = appearance
    }

    package var body: some View {
        SettingsRow(title: title, description: description, appearance: appearance) {
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(Text(verbatim: title))
        }
    }
}

/// Числовая настройка владельца (2026-12-14): подпись, кнопка «−»,
/// текстовое поле со значением, кнопка «+» по бокам. Нативный Stepper
/// прятал значение за шеврони — значение обязано быть видно и правимо.
package struct SettingsNumberRow: View {
    package let title: String
    @Binding package var value: Int
    package let range: ClosedRange<Int>

    private let appearance: PassiveRenderAppearance?
    private let captureStepConfiguration:
        (@MainActor (SettingsNumberLogic.Control, PrimitiveButtonStyleConfiguration, Bool) -> Void)?

    @State private var edit = SettingsNumberEditState()
    @FocusState private var focused: Bool

    package init(title: String, value: Binding<Int>, range: ClosedRange<Int>,
                 appearance: PassiveRenderAppearance? = nil,
                 captureStepConfiguration:
                    (@MainActor (SettingsNumberLogic.Control, PrimitiveButtonStyleConfiguration, Bool) -> Void)? = nil) {
        self.title = title
        self._value = value
        self.range = range
        self.appearance = appearance
        // Only a standalone leaf with an explicit appearance may capture a
        // button configuration. The live settings always retain native style.
        if case .some = appearance {
            self.captureStepConfiguration = captureStepConfiguration
        } else {
            self.captureStepConfiguration = nil
        }
    }

    private var displayLanguage: AppLanguage {
        appearance?.language ?? LocalizationRuntime.currentLanguage
    }

    private var titleColor: Color {
        appearance?.color(\.textPrimary) ?? Color.mimo.textPrimary
    }

    /// - Input: текст поля.
    /// - Output: none.
    /// - What: число из поля в `value`, поле — к фактическому значению.
    /// - Dependencies: `SettingsNumberEditState.commit`.
    private func commit() {
        if let parsed = edit.commit(current: value, in: range), parsed != value {
            value = parsed
            if value != parsed { edit.text = String(value) }
        }
    }

    package var body: some View {
        HStack(spacing: 8) {
            Text(title)
                .interfaceFont(size: 13)
                .foregroundColor(titleColor)

            Spacer(minLength: 8)

            ForEach(SettingsNumberLogic.Control.allCases, id: \.self) { control in
                rowControl(control)
            }
        }
        .onAppear { edit.text = String(value) }
        .onChange(of: value) { _, newValue in
            if !focused { edit.text = String(newValue) }
        }
    }

    /// - Input: decrement, editable field, or increment.
    /// - Output: the corresponding control in the numeric settings row.
    /// - What: renders the control in its stable, tested order.
    /// - Dependencies: `SettingsNumberLogic.Control`, `stepButton`, `commit`.
    @ViewBuilder
    private func rowControl(_ control: SettingsNumberLogic.Control) -> some View {
        switch control {
        case .decrement:
            stepButton(control, icon: "minus", identifier: "settingsNumberMinus")
        case .field:
            TextField("", text: $edit.text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 54)
                .multilineTextAlignment(.center)
                .interfaceFont(size: 13, design: .monospaced)
                .focused($focused)
                .disableAutocorrection(true)
                .onSubmit(commit)
                .onChange(of: focused) { _, isFocused in
                    if !isFocused { commit() }
                }
                .accessibilityLabel(Text(verbatim: control.accessibilityLabel(
                    title: title, language: displayLanguage
                )))
                .accessibilityIdentifier("settingsNumberField")
        case .increment:
            stepButton(control, icon: "plus", identifier: "settingsNumberPlus")
        }
    }

    /// - Input: a direction, icon and id.
    /// - Output: a button enabled only when the current value can step.
    /// - What: rewrites the draft after stepping, even when the field stays focused,
    ///   so a later submit or focus loss cannot undo the click with stale text.
    /// - Dependencies: `SettingsNumberEditState.step` and the value binding.
    private func stepButton(
        _ control: SettingsNumberLogic.Control, icon: String, identifier: String
    ) -> some View {
        styledStepButton(control, icon: icon)
            .controlSize(.small)
            .disabled(edit.nextValue(control, current: value, focused: focused, in: range) == nil)
            .accessibilityLabel(Text(verbatim: control.accessibilityLabel(
                title: title, language: displayLanguage
            )))
            .accessibilityIdentifier(identifier)
    }

    /// - Input: the control and its icon.
    /// - Output: the original numeric button.
    /// - What: updates the draft and the bound number together.
    /// - Dependencies: SettingsNumberEditState and value.
    private func unstyledStepButton(_ control: SettingsNumberLogic.Control, icon: String) -> some View {
        Button {
            if let stepped = edit.step(control, current: value, focused: focused, in: range) {
                value = stepped
                if value != stepped { edit.text = String(value) }
            }
        } label: {
            Image(systemName: icon)
                .frame(width: 22, height: 16)
        }
    }

    /// - Input: the control and its icon.
    /// - Output: the styled button.
    /// - What: preserves the native style except on an explicitly supplied passive fixture.
    /// - Dependencies: unstyledStepButton, CapturedStepStyle.
    @ViewBuilder
    private func styledStepButton(_ control: SettingsNumberLogic.Control, icon: String) -> some View {
        if let captureStepConfiguration {
            unstyledStepButton(control, icon: icon)
                .buttonStyle(CapturedStepStyle(control: control, capture: captureStepConfiguration))
        } else {
            unstyledStepButton(control, icon: icon).buttonStyle(.bordered)
        }
    }

    /// The passive fixture can invoke its own real Button action, and
    /// observe the standard SwiftUI enabled environment. Mounting or
    /// changing enabled state does not trigger an action.
    private struct CapturedStepStyle: PrimitiveButtonStyle {
        let control: SettingsNumberLogic.Control
        let capture: @MainActor (SettingsNumberLogic.Control, Configuration, Bool) -> Void
        @Environment(\.isEnabled) private var isEnabled

        /// - Input: the real numeric button configuration.
        /// - Output: its label and passive capture callbacks.
        /// - What: captures the current configuration and enabled state without invoking it.
        /// - Dependencies: SwiftUI PrimitiveButtonStyle and environment.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .onAppear { capture(control, configuration, isEnabled) }
                .onChange(of: isEnabled) { _, enabled in capture(control, configuration, enabled) }
        }
    }
}

// MARK: - Shared Empty State

@ViewBuilder
/// - Input: заголовок и подзаголовок.
/// - Output: плейсхолдер пустых настроек.
/// - What: две строки текста приглушённым цветом.
/// - Dependencies: `Color.mimo`, `interfaceFont`.
func settingsEmptyState(_ title: String, subtitle: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Text(title)
            .interfaceFont(size: 14)
            .foregroundColor(Color.mimo.textMuted)
        Text(subtitle)
            .interfaceFont(size: 12)
            .foregroundColor(Color.mimo.textSecondary)
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.mimo.surface)
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.border, lineWidth: 1))
    .clipShape(RoundedRectangle(cornerRadius: 8))
}
