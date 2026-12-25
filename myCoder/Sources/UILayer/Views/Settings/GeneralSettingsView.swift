import SwiftUI

package struct GeneralSettingsView: View {
    @EnvironmentObject package var appState: AppState

    private var language: AppLanguage { appState.appLanguage }

    private var terminalFontBinding: Binding<String> {
        Binding(
            get: { appState.settings.terminalFont },
            set: { newValue in appState.updateSettings { $0.terminalFont = newValue } }
        )
    }

    private var inheritTerminalBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.inheritTerminalProfile },
            set: { newValue in appState.updateSettings { $0.inheritTerminalProfile = newValue } }
        )
    }
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(AppLocalization.string(.settingsGeneralTitle, language: language))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)
            
            SettingsCard {
                SettingsRow(
                    title: AppLocalization.string(.settingsAppThemeTitle, language: language),
                    description: AppLocalization.string(
                        appState.appThemeMode == .automatic
                            ? .settingsAppThemeAutoDescription
                            : .settingsAppThemeDescription, language: language)
                ) {
                    // Popover-пикер вместо системного Menu: меню не должно
                    // оставаться поверх чата после закрытия настроек;
                    // «Авто» — первый пункт (owner directive 2026-12-07).
                    AppThemePickerDropdown(
                        title: appState.appThemeMode == .automatic
                            ? AppLocalization.string(.settingsAppThemeAuto, language: language)
                            : appState.appTheme.rawValue,
                        autoTitle: AppLocalization.string(.settingsAppThemeAuto, language: language),
                        isAutomatic: appState.appThemeMode == .automatic,
                        selectedTheme: appState.appTheme,
                        onSelectAuto: { appState.selectAutomaticTheme() },
                        onSelectTheme: { appState.selectAppTheme($0) })
                }
                
                SettingsRow(
                    title: AppLocalization.string(.settingsLanguageTitle, language: language),
                    description: AppLocalization.string(.settingsLanguageDescription, language: language)
                ) {
                    LanguagePickerDropdown(
                        selected: appState.appLanguage,
                        onSelect: { appState.setLanguage($0) }
                    )
                }
                
                SettingsRow(
                    title: AppLocalization.string(.settingsInterfaceZoomTitle, language: language),
                    description: AppLocalization.string(.settingsInterfaceZoomDescription, language: language)
                ) {
                    HStack(spacing: 0) {
                        ForEach(AppSettings.Zoom.allCases, id: \.self) { zoom in
                            Button(action: {
                                appState.updateSettings { $0.zoom = zoom }
                            }) {
                                Text(zoom.rawValue)
                                    .interfaceFont(size: 13, weight: appState.settings.zoom == zoom ? .semibold : .regular)
                                    .foregroundColor(appState.settings.zoom == zoom ? Color.mimo.textPrimary : Color.mimo.textMuted)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(
                                        appState.settings.zoom == zoom
                                            ? RoundedRectangle(cornerRadius: 8)
                                                .fill(Color.mimo.surface)
                                            : nil
                                    )
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HandCursorButtonStyle())
                            .help(zoom.rawValue)
                            .accessibilityLabel(Text(verbatim: AppLocalization.string(.settingsInterfaceZoomTitle, language: language) + ": " + zoom.rawValue))
                            .accessibilityAddTraits(appState.settings.zoom == zoom ? .isSelected : [])
                        }
                    }
                    .padding(4)
                    .background(Color.mimo.backgroundAlt)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }
            }
            
            SettingsCard {
                SettingsToggleRow(
                    title: AppLocalization.string(.settingsInheritTerminalTitle, language: language),
                    description: AppLocalization.string(.settingsInheritTerminalDescription, language: language),
                    isOn: inheritTerminalBinding
                )
                
                SettingsRow(
                    title: AppLocalization.string(.settingsTerminalFontTitle, language: language),
                    description: AppLocalization.string(.settingsTerminalFontDescription, language: language)
                ) {
                    VStack(alignment: .leading, spacing: 6) {
                        TextField(
                            AppLocalization.string(.settingsTerminalFontPlaceholder, language: language),
                            text: terminalFontBinding
                        )
                        .zcodeTextFieldStyle()
                        .interfaceFont(size: 13, design: .monospaced)
                        .accessibilityLabel(Text(verbatim: AppLocalization.string(.settingsTerminalFontTitle, language: language)))

                        Text(TerminalFontResolver.displayLabel(settings: appState.settings, language: language))
                            .interfaceFont(size: 11, design: .monospaced)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                }
            }
            
            SettingsCard {
                SettingsRow(title: L.t(AppLocalizationKey.locHttpProxy), description: L.t(AppLocalizationKey.locRouteModelMcpCommandtoolAndAppRendererEgressTra)) {
                    TextField(L.t(AppLocalizationKey.locLeaveBlankDirect), text: $appState.settings.httpProxy,
                              axis: .vertical)
                        .lineLimit(1...6)
                        .zcodeTextFieldStyle()
                        .interfaceFont(size: 13)
                        .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locHttpProxy)))
                }
            }

            SettingsCard {
                SettingsRow(
                    title: L.t("Interaction mode"),
                    description: L.t(appState.settings.interactionMode == .askWhenUncertain
                        ? "Ask when a choice changes the work"
                        : "Work autonomously; ask only when blocked")
                ) {
                    SettingsMenuLabel(title: L.t(appState.settings.interactionMode == .askWhenUncertain
                        ? "Ask when uncertain" : "Autonomous"), accessibilityTitle: L.t("Interaction mode")) {
                        ForEach(PromptInteractionMode.allCases, id: \.self) { mode in
                            Button(L.t(mode == .askWhenUncertain ? "Ask when uncertain" : "Autonomous")) {
                                appState.updateSettings { $0.interactionMode = mode }
                            }
                        }
                    }
                }
            }

            SettingsCard {
                SettingsRow(
                    title: L.t("Log level"),
                    description: L.t(appState.settings.logLevel == .debug
                        ? "Debug — adds noisy streaming diagnostics"
                        : "Info — normal events and errors")
                ) {
                    SettingsMenuLabel(title: L.t(appState.settings.logLevel.rawValue), accessibilityTitle: L.t("Log level")) {
                        ForEach(AppSettings.LogLevel.allCases, id: \.self) { level in
                            Button(L.t(level.rawValue)) {
                                appState.updateSettings { $0.logLevel = level }
                            }
                        }
                    }
                }
                SettingsToggleRow(
                    title: L.t("Stream diagnostics"),
                    description: L.t("Writes raw SSE lines and agent iterations to ~/.mycoder/logs/diagnostics (rotated, secrets masked). Files can grow fast."),
                    isOn: Binding(
                        get: { appState.settings.diagnosticsEnabled },
                        set: { value in appState.updateSettings { $0.diagnosticsEnabled = value } }
                    )
                )
                SettingsRow(
                    title: L.t("Open Logs Folder"),                    description: L.t("Log files are capped at 10 MB each; at most five files (50 MB) per log.")
                ) {
                    Button(L.t("Open Logs Folder")) {
                        let logs = MyCoderPaths.logFile(
                            name: "api-server.log",
                            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
                        ).deletingLastPathComponent()
                        appState.openFolderInFinder(logs.path)
                    }
                    .buttonStyle(HandCursorButtonStyle())
                }
            }

            SettingsCard {
                SettingsRow(
                    title: L.t("Silent stream card after, minutes"),
                    description: L.t("While the connection is silent the status shows how long there was no data; after this many minutes a card offers to reconnect. The turn is never ended by silence.")
                ) {
                    TextField("10", value: Binding(
                        get: { appState.settings.streamSilenceMinutes },
                        set: { value in
                            appState.updateSettings { $0.streamSilenceMinutes = min(max(value, 1), 120) }
                        }
                    ), format: .number)
                    .frame(width: 70)
                    .zcodeTextFieldStyle()
                    .interfaceFont(size: 13)
                    .accessibilityLabel(Text(verbatim: L.t("Silent stream card after, minutes")))
                }
            }
            
            SettingsCard {
                SettingsToggleRow(
                    title: L.t(AppLocalizationKey.settingsInputDropdownTitle),
                    description: L.t(AppLocalizationKey.settingsInputDropdownDescription),
                    isOn: Binding(
                        get: { appState.inputDropdownEnabled },
                        set: { appState.inputDropdownEnabled = $0 }
                    )
                )
            }
        }
    }
}

package struct CodePreviewSettingsView: View {
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.locCodePreview))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)
            
            SettingsCard {
                SettingsRow(title: L.t(AppLocalizationKey.locLightCodeTheme), description: L.t(AppLocalizationKey.locThemeUsedForCodeBlocksWhileTheInterfaceLightMod)) {
                    SettingsMenuLabel(title: appState.settings.lightCodeTheme, accessibilityTitle: L.t(AppLocalizationKey.locLightCodeTheme)) {
                        ForEach([L.t(AppLocalizationKey.locGitHubLight), L.t(AppLocalizationKey.locGitHubDark), L.t(AppLocalizationKey.locOneLight), L.t(AppLocalizationKey.locSolarizedLight)], id: \.self) { theme in
                            Button(theme) {
                                appState.updateSettings { $0.lightCodeTheme = theme }
                            }
                        }
                    }
                }

                SettingsRow(title: L.t(AppLocalizationKey.locDarkCodeTheme), description: L.t(AppLocalizationKey.locThemeUsedForCodeBlocksWhileTheInterfaceDarkMode)) {
                    SettingsMenuLabel(title: appState.settings.darkCodeTheme, accessibilityTitle: L.t(AppLocalizationKey.locDarkCodeTheme)) {
                        ForEach([L.t(AppLocalizationKey.locGitHubDark), L.t(AppLocalizationKey.locGitHubLight), L.t(AppLocalizationKey.locOneDark), L.t(AppLocalizationKey.locSolarizedDark), L.t(AppLocalizationKey.locDracula)], id: \.self) { theme in
                            Button(theme) {
                                appState.updateSettings { $0.darkCodeTheme = theme }
                            }
                        }
                    }
                }
                
                SettingsToggleRow(title: L.t(AppLocalizationKey.locShowLineNumbers), description: L.t(AppLocalizationKey.locDisplayLineNumbersCodePreviews), isOn: $appState.settings.showLineNumbers)
                
                SettingsToggleRow(title: L.t(AppLocalizationKey.locWrapLongLines), description: L.t(AppLocalizationKey.locWrapLongContentInsideThePreviewAreaAutomaticall), isOn: $appState.settings.wrapLongLines)
                
                SettingsRow(title: L.t(AppLocalizationKey.locCodeFontSize), description: L.t(AppLocalizationKey.locAdjustTheDefaultFontSizeUsedCodePreviews)) {
                    SettingsCodeFontSizeSlider(
                        title: L.t(AppLocalizationKey.locCodeFontSize),
                        value: $appState.settings.codeFontSize
                    )
                }
            }
        }
    }
}
