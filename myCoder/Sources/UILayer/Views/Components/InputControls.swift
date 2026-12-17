import SwiftUI
import AppKit

package struct AccessLevelMenu: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.composerSelectorCompact) private var compact

    private var canSelectPlan: Bool {
        ProviderCapabilityGates.canSelectPlanAgent(
            modelID: appState.effectiveSelectedModel(),
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            providers: appState.serverProviders,
            customProviders: appState.customProviders
        )
    }

    package var body: some View {
        Menu {
            ForEach(AccessLevel.allCases) { level in
                Button(action: { appState.accessLevel = level }) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: level.icon)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(level.displayName)
                                .interfaceFont(size: 12, weight: .medium)
                            Text(level.displayDescription)
                                .interfaceFont(size: 11)
                                .foregroundColor(.secondary)
                        }
                        if appState.accessLevel == level {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
            Divider()
            Button(action: { appState.agentMode = .plan }) {
                HStack {
                    Image(systemName: AgentMode.plan.icon)
                    Text(L.t(AppLocalizationKey.locSwitchPlanAgent))
                }
            }
            .disabled(!canSelectPlan)
            .overlay {
                if !canSelectPlan {
                    // `.help()` doesn't render on disabled controls — put the
                    // explanation on a transparent hit-testable overlay instead.
                    Color.clear.contentShape(Rectangle())
                        .help(L.t(AppLocalizationKey.locPlanModeUnavailable))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.accessLevel.icon)
                    .interfaceFont(size: 11)
                if !compact {
                    Text(ComposerSelectorLabelLogic.truncate(appState.accessLevel.displayName))
                        .interfaceFont(size: 11)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: InputLayout.composerSelectorMaxWidth)
            .clipped()
            .foregroundColor(Color.mimo.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .help(appState.accessLevel.displayName)
    }
}

package struct AgentModeMenu: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.composerSelectorCompact) private var compact

    private var canSelectPlan: Bool {
        ProviderCapabilityGates.canSelectPlanAgent(
            modelID: appState.effectiveSelectedModel(),
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            providers: appState.serverProviders,
            customProviders: appState.customProviders
        )
    }

    package var body: some View {
        Menu {
            ForEach(AgentMode.allCases) { mode in
                Button(action: { appState.agentMode = mode }) {
                    HStack {
                        Image(systemName: mode.icon)
                        Text(mode.displayName)
                        if appState.agentMode == mode {
                            Spacer()
                            Image(systemName: "checkmark")
                        }
                    }
                }
                .disabled(mode == .plan && !canSelectPlan)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.agentMode.icon)
                    .interfaceFont(size: 11)
                if !compact {
                    Text(ComposerSelectorLabelLogic.truncate(appState.agentMode.displayName))
                        .interfaceFont(size: 11)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: InputLayout.composerSelectorMaxWidth)
            .clipped()
            .foregroundColor(Color.mimo.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .help(canSelectPlan ? appState.agentMode.displayName : (ProviderCapabilityGates.planAgentDisabledReason(
            modelID: appState.effectiveSelectedModel(),
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            providers: appState.serverProviders,
            customProviders: appState.customProviders
        ) ?? ""))
    }
}

package struct ProviderSelectorMenu: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.composerSelectorCompact) private var compact

    private var options: [ProviderOption] {
        appState.providerOptions
    }

    private var selectedName: String {
        let name = options.first(where: { $0.id == appState.selectedProviderID })?.name
            ?? L.t(AppLocalizationKey.locProvider)
        // Never render an empty label: an invisible menu looks like the
        // provider "disappeared" from the toolbar.
        return name.isEmpty ? L.t(AppLocalizationKey.locProvider) : name
    }

    package var body: some View {
        Menu {
            if options.isEmpty {
                Text(L.t(AppLocalizationKey.locConnectTheLocalAgentAddCustomProvider))
                    .interfaceFont(size: 11)
            } else {
                ForEach(options) { option in
                    Button(action: { appState.selectProvider(option.id) }) {
                        HStack {
                            Text(option.name)
                            if option.isCustom {
                                Text(L.t(AppLocalizationKey.locCustom))
                                    .interfaceFont(size: 10)
                                    .foregroundColor(Color.mimo.textMuted)
                            }
                            if appState.selectedProviderID == option.id {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
            Divider()
            Button(L.t(AppLocalizationKey.locManageProviders)) {
                appState.showSettings = true
                appState.settingsTab = .providers
            }
        } label: {
            HStack(spacing: 4) {
                if compact {
                    Image(systemName: "server.rack")
                        .interfaceFont(size: 11)
                } else {
                    Text(ComposerSelectorLabelLogic.truncate(selectedName))
                        .interfaceFont(size: 11)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: InputLayout.composerSelectorMaxWidth)
            .clipped()
            .foregroundColor(appState.selectedProviderID.isEmpty ? Color.mimo.textMuted : Color.mimo.textSecondary)
            .help(selectedName)
        }
        .menuStyle(.borderlessButton)
    }
}

// EffortSelectorMenu and WebEffortMenu were REMOVED (user directive
// 2026-09-06): effort for web providers is discovered together with each
// model in the probe cycle and injected by the driver — there is no manual
// brain/effort control anywhere in the composer.

package struct VariantMenu: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.composerSelectorCompact) private var compact

    private var availableVariants: [String] {
        appState.availableVariantsForSelectedModel
    }

    private var disabledReason: String? {
        ProviderCapabilityGates.variantMenuDisabledReason(
            modelID: appState.effectiveSelectedModel(),
            providerID: appState.selectedProviderID.isEmpty ? nil : appState.selectedProviderID,
            providers: appState.serverProviders,
            customProviders: appState.customProviders
        )
    }

    package var body: some View {
        Menu {
            if availableVariants.isEmpty {
                Text(disabledReason ?? L.t(AppLocalizationKey.locNoVariants))
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
            } else {
                ForEach(availableVariants, id: \.self) { variant in
                    Button(action: { appState.selectedVariant = variant }) {
                        HStack {
                            Text(ProviderSettingsLogic.variantLabel(variant))
                            if appState.selectedVariant == variant {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3")
                    .interfaceFont(size: 11)
                if !compact {
                    Text(ComposerSelectorLabelLogic.truncate(appState.selectedVariant.isEmpty ? L.t(AppLocalizationKey.locVariantPlaceholder) : ProviderSettingsLogic.variantLabel(appState.selectedVariant)))
                        .interfaceFont(size: 11)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: InputLayout.composerSelectorMaxWidth)
                        .clipped()
                }
            }
            .foregroundColor(availableVariants.isEmpty ? Color.mimo.textMuted : Color.mimo.textSecondary)
        }
        .menuStyle(.borderlessButton)
        .disabled(availableVariants.isEmpty)
        .help(disabledReason ?? "")
    }
}

package struct CompactMessageTextField: View {
    @Environment(\.interfaceFontScale) private var interfaceFontScale
    @Binding package var text: String
    package let placeholder: String
    package var onSubmit: (() -> Void)? = nil
    package var compactSingleLine: Bool = false
    package var focusRequest: Int = 0
    package var maxHeightOverride: CGFloat? = nil
    /// Ширина контента, измеренная SwiftUI. Высота поля считается из неё —
    /// AppKit-слой не меняет свой frame (см. `PromptAutogrowLogic`).
    @State private var contentWidth: CGFloat = 0

    private var minHeight: CGFloat {
        compactSingleLine ? InputLayout.compactTextHeight : InputLayout.textMinHeight(scale: interfaceFontScale)
    }

    private var maxHeight: CGFloat {
        maxHeightOverride ?? InputLayout.textMaxHeight(scale: interfaceFontScale)
    }

    private var resolvedHeight: CGFloat {
        PromptAutogrowLogic.height(
            text: text,
            width: contentWidth,
            fontSize: InterfaceTypography.scaled(14, scale: interfaceFontScale),
            minHeight: minHeight,
            maxHeight: maxHeight
        )
    }

    package var body: some View {
        ZeroInsetTextField(
            text: $text,
            placeholder: placeholder,
            multiline: true,
            fontSize: InterfaceTypography.scaled(14, scale: interfaceFontScale),
            focusRequest: focusRequest,
            onSubmit: onSubmit
        )
        .frame(maxWidth: .infinity)
        .frame(height: resolvedHeight)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { contentWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in
                        contentWidth = width
                    }
            }
        )
        // The I-beam over the composer is provided by the text view's own
        // cursor rects (ZeroInsetTextView.resetCursorRects), not by hover
        // push/pop — hover-based cursors race with the global StuckCursorFix
        // monitor and the arrow stayed (user report 2026-10-30).
    }
}

package struct MessageInputToolbar: View {
    @Binding package var messageText: String
    @Binding package var showFilePicker: Bool
    @Binding package var showPlusMenu: Bool
    package var showPhotoPicker: Binding<Bool>? = nil
    package let isLoading: Bool
    package let canSend: Bool
    package let onSend: () -> Void
    package let onStop: () -> Void
    /// Round 8 P1: why sending is currently blocked (shown on the send button).
    package var disabledReason: String? = nil

    /// Измеренная ширина тулбара: по ней считается раскладка селектов
    /// (`ComposerToolbarLayout`), а не идеальные ширины меток.
    @State private var toolbarWidth: CGFloat = 0
    @Environment(\.interfaceFontScale) private var interfaceFontScale

    private var showsVariantMenu: Bool {
        appState.availableWebEffortsForSelectedProvider.isEmpty
            && !appState.isSelectedWebProvider
            && !appState.availableVariantsForSelectedModel.isEmpty
    }

    private var showsParametersButton: Bool {
        ModelSelectionPresentationLogic.shouldShowParameters(
            selectedModel: appState.selectedModel,
            effectiveModel: appState.effectiveSelectedModel()
        )
    }

    /// Второстепенные селекты тулбара: режим, доступ (не в read-only
    /// режимах), маршрутизация, провайдер и вариант при его наличии.
    private var secondarySelectorCount: Int {
        var count = routesPerRole ? 2 : 3
        if !PlanModeToolPolicy.isReadOnlyMode(appState.agentMode) { count += 1 }
        if showsVariantMenu && !routesPerRole { count += 1 }
        return count
    }

    /// S12: в «Маршрутах по ролям» модель выбирается у каждой роли, поэтому
    /// провайдер, модель, параметры и вариант в тулбаре скрыты.
    private var routesPerRole: Bool { appState.modelRoutingConfiguration.mode == .perRole }

    /// S11: раскладка по ширине и масштабу — кнопки не вылезают за края.
    private var layout: ComposerToolbarLayout {
        ComposerToolbarLayout.make(
            containerWidth: toolbarWidth,
            scale: interfaceFontScale,
            secondaryCount: secondarySelectorCount,
            hasParameters: showsParametersButton && !routesPerRole,
            isLoading: isLoading
        )
    }

    private var selectorWidth: CGFloat { layout.selectorWidth }
    
    package var body: some View {
        HStack(spacing: InputLayout.toolbarSpacing) {
            Button(action: { showPlusMenu = true }) {
                Image(systemName: "plus")
                    .interfaceFont(size: 16, weight: .medium)
                    .foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
            .popover(isPresented: $showPlusMenu) {
                PlusMenuView(
                    messageText: $messageText,
                    showFilePicker: $showFilePicker,
                    isPresented: $showPlusMenu,
                    showPhotoPicker: showPhotoPicker,
                    canUseTools: canUseTools
                )
            }
            
            // Mode selector comes first; the access-level selector is hidden
            // in read-only modes (plan/compose), where no approval prompts are
            // shown at all (user directive 2026-11-05).
            AgentModeMenu()
                .composerSelectorChrome(maxWidth: selectorWidth)

            // В режиме оркестратора селектор доступа не действует: изменения
            // одобряет оркестратор (owner 2026-12-13), поэтому он скрыт.
            if !PlanModeToolPolicy.isReadOnlyMode(appState.agentMode),
               appState.effectiveContextMode != .orchestrator {
                AccessLevelMenu()
                    .composerSelectorChrome(maxWidth: selectorWidth)
            }

            // Селект режима контекста (owner report 2026-12-06): раньше жил
            // оверлеем на поле ввода и не рендерился в новом композере —
            // перенесён в тулбар рядом с остальными селектами.
            ContextModePicker()
                .composerSelectorChrome(maxWidth: ComposerToolbarLayout.contextWidth * interfaceFontScale)

            Spacer(minLength: ComposerToolbarLayout.spacerMin)

            // Selectors share the remaining width evenly (space-between via
            // flexible frames) and never drop below ~10 visible characters:
            // the card is at most 680pt wide, so fixed 160pt labels used to
            // squeeze the provider label to zero width.
            // M1: per-role routing selector (single model vs role routes) —
            // перед провайдером (директива владельца 2026-12-05).
            ModelRoutingMenu()
                .composerSelectorChrome(maxWidth: routesPerRole ? layout.modelWidth : selectorWidth)
            if !routesPerRole {
                ProviderSelectorMenu()
                    .composerSelectorChrome(maxWidth: selectorWidth)
                ModelPickerDropdown()
                    .composerSelectorChrome(maxWidth: layout.modelWidth)
            }
            // Model call-parameters popover (plan Раздел 13 п.14).
            if showsParametersButton && !routesPerRole {
                ModelParametersButton()
                ForceAllToolsButton()
            }
            // Audit 2026-09-06 (user directive): NO effort/brain button for
            // web providers — effort is discovered together with each model
            // (probe cycle) and injected by the driver automatically. The
            // server-variant menu also stays hidden for web providers so a
            // brain icon NEVER appears next to a web model.
            if showsVariantMenu && !routesPerRole {
                VariantMenu()
                    .composerSelectorChrome(maxWidth: selectorWidth)
            }
            
            SendStopButton(
                isLoading: isLoading,
                canSend: canSend,
                onSend: onSend,
                onStop: onStop,
                disabledReason: disabledReason
            )
            .fixedSize()
        }
        .environment(\.composerSelectorCompact, layout.compactSecondary)
        .padding(.trailing, ComposerToolbarLayout.trailingInset * interfaceFontScale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { proxy in
                Color.clear
                    .onAppear { toolbarWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newValue in toolbarWidth = newValue }
            }
        )
    }

    @EnvironmentObject private var appState: AppState

    private var canUseTools: Bool {
        appState.supportsToolcallForSelection
    }
}

package struct SendStopButton: View {
    package let isLoading: Bool
    package let canSend: Bool
    package let onSend: () -> Void
    package let onStop: () -> Void
    /// Round 8 P1: human-readable reason the send is blocked (shown as a
    /// tooltip and via the icon color) instead of a silent no-op button.
    package var disabledReason: String? = nil

    package var body: some View {
        if isLoading {
            // While the model works the composer keeps a queue action so the
            // user can add follow-up messages instead of being blocked.
            HStack(spacing: 6) {
                Button(action: onSend) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.circle.fill")
                            .interfaceFont(size: 24)
                            .foregroundColor(canSend ? Color.mimo.brand : Color.mimo.textMuted)
                        Image(systemName: "plus")
                            .interfaceFont(size: 8, weight: .bold)
                            .foregroundColor(Color.mimo.brand)
                            .offset(x: 3, y: 3)
                    }
                }
                .buttonStyle(HandCursorButtonStyle())
                .disabled(!canSend)
                .help(canSend
                    ? L.t(AppLocalizationKey.locQueueMessage)
                    : (disabledReason ?? L.t(AppLocalizationKey.locSendMessage)))

                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill")
                        .interfaceFont(size: 24)
                        .foregroundColor(Color.mimo.error)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locStopGeneration))
            }
        } else {
            Button(action: onSend) {
                Image(systemName: "arrow.up.circle.fill")
                    .interfaceFont(size: 24)
                    .foregroundColor(
                        canSend ? Color.mimo.brand
                        : (disabledReason != nil ? Color.mimo.error : Color.mimo.textMuted)
                    )
            }
            .buttonStyle(HandCursorButtonStyle())
            .disabled(!canSend)
            .help(disabledReason ?? L.t(AppLocalizationKey.locSendMessage))
        }
    }
}

package struct WorkedTimeSeparator: View {
    package let label: String
    
    package var body: some View {
        HStack(spacing: 12) {
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1)
            Text(label)
                .interfaceFont(size: 11)
                .foregroundColor(Color.mimo.textMuted)
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }
}

package struct RemoteConnectionSheet: View {
    @EnvironmentObject package var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var host: String = ""
    @State private var port: String = ""
    @State private var isConnecting = false
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(L.t(AppLocalizationKey.locRemoteConnection))
                .interfaceFont(size: 18, weight: .semibold)
                .foregroundColor(Color.mimo.textPrimary)
            
            Text(L.t(AppLocalizationKey.locConnectLocalAgentInstanceAnotherHost))
                .interfaceFont(size: 13)
                .foregroundColor(Color.mimo.textSecondary)
            
            HStack(spacing: 12) {
                TextField(L.t(AppLocalizationKey.locHost), text: $host)
                    .zcodeTextFieldStyle()
                TextField(L.t(AppLocalizationKey.locPort), text: $port)
                    .zcodeTextFieldStyle()
                    .frame(width: 80)
            }
            
            HStack {
                Spacer()
                Button(L.t(AppLocalizationKey.locCancel)) { dismiss() }
                    .buttonStyle(HandCursorButtonStyle())
                    .foregroundColor(Color.mimo.textSecondary)
                Button(isConnecting ? L.t(AppLocalizationKey.locConnecting) : L.t(AppLocalizationKey.locConnect)) {
                    guard let portInt = Int(port), !host.isEmpty else { return }
                    isConnecting = true
                    Task {
                        await appState.connectToServe(hostname: host, port: portInt)
                        await MainActor.run {
                            isConnecting = false
                            dismiss()
                        }
                    }
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(Color.mimo.brand)
                .disabled(host.isEmpty || port.isEmpty || isConnecting)
            }
        }
        .padding(24)
        .frame(width: 400)
        .background(Color.mimo.background)
        .onAppear {
            host = appState.serverHost
            port = String(appState.serverPort)
        }
    }
}
