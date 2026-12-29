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
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .interfaceFont(size: 8, weight: .semibold)
                }
            }
            .foregroundColor(appState.selectedProviderID.isEmpty ? Color.mimo.textMuted : Color.mimo.textSecondary)
            .composerChip()
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(HandCursorButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("composerProviderChip")
        .accessibilityLabel(selectedName)
        .help(selectedName)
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
        !appState.availableVariantsForSelectedModel.isEmpty
    }

    private var showsParametersButton: Bool {
        ModelSelectionPresentationLogic.shouldShowParameters(
            selectedModel: appState.selectedModel,
            effectiveModel: appState.effectiveSelectedModel()
        )
    }

    private var modelControls: ComposerToolbarModelControls {
        ComposerToolbarModelControls(
            mode: appState.modelRoutingConfiguration.mode,
            hasModelParameters: showsParametersButton,
            hasVariants: showsVariantMenu
        )
    }

    private var showsAccessLevel: Bool {
        !PlanModeToolPolicy.isReadOnlyMode(appState.agentMode) && appState.effectiveContextMode != .orchestrator
    }

    /// - Input: the model controls being rendered.
    /// - Output: the width and visibility budget for the toolbar.
    /// - What: reserves slots for the active model selectors and fixed controls.
    /// - Dependencies: `ComposerToolbarLayout`, agent mode and measured width.
    private func toolbarLayout(for modelControls: ComposerToolbarModelControls) -> ComposerToolbarLayout {
        let accessWidthSlots = showsAccessLevel ? 1 : 0
        return ComposerToolbarLayout.make(
            containerWidth: toolbarWidth,
            scale: interfaceFontScale,
            secondaryCount: 1 + accessWidthSlots + modelControls.secondarySelectorCount,
            hasParameters: modelControls.hasParameters,
            isLoading: isLoading,
            routingUsesModelWidth: modelControls.routingUsesModelWidth,
            hasVariant: modelControls.ordered.contains(.variant)
        )
    }

    package var body: some View {
        let controls = modelControls
        let layout = toolbarLayout(for: controls)
        let stack = layout.wraps
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: InputLayout.toolbarSpacing))
            : AnyLayout(HStackLayout(spacing: InputLayout.toolbarSpacing))
        stack {
            toolbarRow(scrolls: layout.scrollsLeadingControls) {
                leadingControls(selectorWidth: layout.selectorWidth)
            }
            trailingControls(controls, layout: layout)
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

    /// - Input: the existing trailing controls and their size budget.
    /// - Output: selectors followed by the same Send/Stop controls.
    /// - What: on the narrowest center panes, keep Send/Stop outside the scrollable strip.
    /// - Dependencies: ComposerToolbarLayout, SendStopButton.
    private func trailingControls(_ controls: ComposerToolbarModelControls, layout: ComposerToolbarLayout) -> some View {
        let stack = layout.separatesSendActions
            ? AnyLayout(VStackLayout(alignment: .trailing, spacing: InputLayout.toolbarSpacing))
            : AnyLayout(HStackLayout(spacing: InputLayout.toolbarSpacing))
        return stack {
            toolbarRow(scrolls: layout.scrollsModelControls) {
                HStack(spacing: InputLayout.toolbarSpacing) {
                    ForEach(controls.ordered, id: \.self) { control in
                        modelControl(control, layout: layout)
                    }
                }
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
        .fixedSize(horizontal: !layout.scrollsModelControls, vertical: true)
    }

    /// - Input: a toolbar strip and whether its natural width exceeds the pane.
    /// - Output: the same controls, reachable through horizontal scrolling if needed.
    /// - What: keep clipped chips and menus reachable without making Send/Stop scroll.
    /// - Dependencies: SwiftUI ScrollView.
    @ViewBuilder
    private func toolbarRow<Row: View>(scrolls: Bool, @ViewBuilder content: () -> Row) -> some View {
        if scrolls {
            ScrollView(.horizontal) {
                content().fixedSize()
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            content()
        }
    }

    /// - Input: available width per secondary selector.
    /// - Output: the leading actions, with the same access policy as the width calculation.
    /// - What: keep the current agent, permissions and context menus on one row.
    /// - Dependencies: InputLayout, ComposerToolbarLayout.
    private func leadingControls(selectorWidth: CGFloat) -> some View {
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
            if showsAccessLevel {
                AccessLevelMenu()
                    .composerSelectorChrome(maxWidth: selectorWidth)
            }

            // Селект режима контекста (owner report 2026-12-06): раньше жил
            // оверлеем на поле ввода и не рендерился в новом композере —
            // перенесён в тулбар рядом с остальными селектами.
            ContextModePicker()
                .composerSelectorChrome(maxWidth: ComposerToolbarLayout.contextWidth * interfaceFontScale)

            Spacer(minLength: ComposerToolbarLayout.spacerMin * interfaceFontScale)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// - Input: a model control and its calculated width budget.
    /// - Output: the corresponding toolbar view.
    /// - What: renders the control in the order supplied by the presentation.
    /// - Dependencies: the existing model selectors and action buttons.
    @ViewBuilder
    private func modelControl(
        _ control: ComposerToolbarModelControls.Control,
        layout: ComposerToolbarLayout
    ) -> some View {
        switch control {
        case .routing:
            ModelRoutingMenu()
                .environment(\.composerSelectorCompact, layout.compactRouting)
                .environment(\.composerChipWidth, layout.routingWidth)
        case .provider:
            ProviderSelectorMenu()
                .environment(\.composerSelectorCompact, layout.compactProvider)
                .environment(\.composerChipWidth, layout.providerWidth)
        case .model:
            ModelPickerDropdown()
                .environment(\.composerChipWidth, layout.modelWidth)
        case .parameters:
            ModelParametersButton()
        case .forceAllTools:
            ForceAllToolsButton()
        case .variant:
            VariantMenu()
                .composerSelectorChrome(maxWidth: layout.selectorWidth)
        }
    }

    @EnvironmentObject private var appState: AppState

    private var canUseTools: Bool {
        appState.supportsToolcallForSelection
    }
}
