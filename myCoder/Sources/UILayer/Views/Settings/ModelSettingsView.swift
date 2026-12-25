import AppKit
import SwiftUI


package struct ModelSettingsView: View {
    package let availableWidth: CGFloat
    @EnvironmentObject package var appState: AppState
    @State package var showAddProvider = false
    @State package var newProviderName = ""
    @State package var newProviderType: ProviderType = .openAI
    @State package var newProviderURL = ""
    @State package var newProviderKeysPool: [String] = []
    
    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.locModelSettings))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)
            
            Text(L.t(AppLocalizationKey.locConfigureModelProvidersAndManageAvailableModels))
                .interfaceFont(size: 14)
                .foregroundColor(Color.mimo.textSecondary)
            
            ModelSettingsProviderColumns(
                showAddProvider: $showAddProvider,
                availableWidth: availableWidth
            )
        }
        .sheet(isPresented: $showAddProvider) {
            AddProviderSheet(
                isPresented: $showAddProvider,
                name: $newProviderName,
                type: $newProviderType,
                url: $newProviderURL,
                keys: $newProviderKeysPool
            )
            .environmentObject(appState)
            .environment(appState.environment)
            .environment(appState.uiServices)
        }
    }

}

package struct ModelSettingsProviderColumns: View, ModelParameterEditorOpening {
    @EnvironmentObject package var appState: AppState
    @Binding package var showAddProvider: Bool
    package let availableWidth: CGFloat
    @State package var detailProviderID: String = ""
    @State package var customBaseURLDraft: String = ""
    @State package var parameterModelID: String = ""
    @State package var parameterProviderID: String = ""
    @State package var parameterTemperature: String = ""
    @State package var parameterMaxTokens: String = ""
    @State package var parameterTopP: String = ""
    @State package var parameterSystemPrompt: String = ""
    @State package var parameterError: String?
    @State package var modelSearchQuery: String = ""
    @State package var modelSortOrder: ModelSortOrder = .name
    /// Collapsed model families in the provider model list.
    @State package var collapsedModelFamilies: Set<String> = []
    @State package var providerNameDraft: String = ""
    @State package var localRefreshMessage: String?
    @State package var providerPendingDelete: ProviderOption?
    @State package var providerRevision: Int = 0
    @State package var didRefreshProvider = false
    @State package var localHostDraft: String = ""
    @State package var localPortDraft: String = ""
    @State package var editingModelProviderID: String = ""
    @State package var cloneModelProviderID: String = ""
    @State package var cloneSourceModelID: String = ""
    @State package var cloneModelDraft: String = ""
    @State package var newModelProviderID: String = ""
    @State package var newModelDraft: String = ""
    @State package var editingModelID: String = ""
    @State package var editingModelDraft: String = ""
    @State package var customRequestLimitDraft: String = ""
    @State package var customTokenQuotaDraft: String = ""
    @State package var customPerKeyLimitDraft: String = ""
    @State package var customDefaultMaxTokensDraft: String = ""
    /// Строки полей резервных API-ключей (первая — основной ключ).
    @State package var apiKeysPoolRows: [String] = []

    package var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L.t(AppLocalizationKey.locProvidersModels))
                    .interfaceFont(size: 16, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Spacer()
                Button(action: { showAddProvider = true }) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                        Text(L.t(AppLocalizationKey.locAddProvider1))
                    }
                    .interfaceFont(size: 13)
                    .foregroundColor(Color.mimo.brand)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locAddProvider1))
            }

            if layoutMode == .wide {
                HStack(alignment: .top, spacing: 12) {
                    providerListColumn
                        .frame(width: 200)
                    providerDetailColumn
                        .frame(width: 240)
                    modelsColumn
                        .frame(minWidth: 280, maxWidth: .infinity, alignment: .topLeading)
                        .layoutPriority(1)
                }
                // Custom-provider credentials and endpoint controls need more
                // room than the old 320pt card allowed; otherwise the Save /
                // Refresh actions were clipped and effectively unreachable.
                .frame(height: 480)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        providerListColumn
                            .frame(maxWidth: .infinity)
                        providerDetailColumn
                            .frame(maxWidth: .infinity)
                    }
                    .frame(height: 240)

                    modelsColumn
                        .frame(maxWidth: .infinity, minHeight: 160, alignment: .topLeading)
                }
            }

        }
        .onAppear {
            if detailProviderID.isEmpty {
                // Prefill so Details/Models are populated instead of blank.
                detailProviderID = appState.selectedProviderID.isEmpty
                    ? (options.first?.id ?? "")
                    : appState.selectedProviderID
            }
        }
        .onChange(of: appState.selectedProviderID) { _, newValue in
            if !newValue.isEmpty {
                detailProviderID = newValue
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .providersChanged)) { _ in
            providerRevision &+= 1
            if !options.contains(where: { $0.id == detailProviderID }) {
                detailProviderID = options.first?.id ?? ""
            }
        }
        .alert(item: $providerPendingDelete) { option in
            Alert(
                title: Text(L.t(AppLocalizationKey.locRemoveProvider)),
                message: Text(option.name),
                primaryButton: .destructive(Text(L.t(AppLocalizationKey.locRemoveProvider))) {
                    removeProvider(option)
                },
                secondaryButton: .cancel()
            )
        }
    }


}

@MainActor
package enum CustomProviderCardLabel {
    /// - Input: the provider name as display text.
    /// - Output: a single-line SwiftUI label.
    /// - What: keeps the card header compact and truncates the name at the tail.
    /// - Dependencies: Text, interfaceFont.
    package static func name(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: 14, weight: .semibold)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// - Input: the provider address as display text.
    /// - Output: a single-line monospaced SwiftUI label.
    /// - What: truncates in the middle to retain both ends of a long address.
    /// - Dependencies: Text, interfaceFont.
    package static func address(_ text: String) -> some View {
        Text(text)
            .interfaceFont(size: 11, design: .monospaced)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

package struct CustomProviderCard: View {
    package let provider: CustomProvider
    @EnvironmentObject package var appState: AppState
    
    package var body: some View {
        SettingsCard {
            HStack {
                Image(systemName: provider.type.icon)
                    .interfaceFont(size: 20)
                CustomProviderCardLabel.name(provider.name)
                
                Text(provider.type.rawValue)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textMuted)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.mimo.surface)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                
                Spacer()

                Toggle(provider.name, isOn: Binding(
                    get: { provider.isEnabled },
                    set: { appState.setProviderEnabled(provider.id, isEnabled: $0) }
                ))
                .labelsHidden()
                .toggleStyle(.dotSized)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
                .help(provider.isEnabled ? L.t(AppLocalizationKey.locDisable) : L.t(AppLocalizationKey.locEnable))

                Button(action: {
                    appState.removeCustomProvider(provider)
                }) {
                    Image(systemName: "trash")
                        .interfaceFont(size: 12)
                        .foregroundColor(Color.mimo.error)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locRemoveProvider))
            }
            
            Divider()
                .padding(.vertical, 8)
            
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L.t(AppLocalizationKey.locUrl))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                    CustomProviderCardLabel.address(provider.baseURL)
                        .foregroundColor(Color.mimo.textSecondary)
                }
                
                if !provider.models.isEmpty {
                    HStack {
                        Text(L.t(AppLocalizationKey.locModels1))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textMuted)
                        Text(L.t(AppLocalizationKey.locAvailableCount, provider.models.count))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                    }
                }
            }
        }
    }
}

package struct AddProviderSheet: View {
    @Binding package var isPresented: Bool
    @Binding package var name: String
    @Binding package var type: ProviderType
    @Binding package var url: String
    /// Единый список API-ключей: первая строка — основной ключ, остальные —
    /// пул. Отдельного поля «API-ключ» нет (директива 2026-11-14).
    @Binding package var keys: [String]
    @EnvironmentObject package var appState: AppState
    @State package var isTesting = false
    @State package var testResult: String?
    @State private var testSucceeded: Bool?
    @State package var supportsTools = true
    @State package var acpEnabled = false
    @State package var requiresAPIKey = true
    
    package var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L.t(AppLocalizationKey.locAddProvider))
                    .interfaceFont(size: 16, weight: .semibold)
                Spacer()
                Button(action: { isPresented = false }) {
                    Image(systemName: "xmark.circle.fill")
                        .interfaceFont(size: 16)
                        .foregroundColor(Color.mimo.textMuted)
                }
                .buttonStyle(HandCursorButtonStyle())
                .help(L.t(AppLocalizationKey.locClose))
            }
            .padding(16)
            
            Divider()
            
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.t(AppLocalizationKey.locProviderType))
                            .interfaceFont(size: 13, weight: .medium)
                            .foregroundColor(Color.mimo.textPrimary)
                        
                        Picker(L.t(AppLocalizationKey.locProviderType), selection: $type) {
                            ForEach(ProviderType.selectableTypes) { t in
                                Label(t.rawValue, systemImage: t.icon).tag(t)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onChange(of: type) { _, newType in
                            url = newType.defaultURL
                            requiresAPIKey = ProviderEndpointLogic.defaultRequiresAPIKey(for: newType)
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.t(AppLocalizationKey.locName))
                            .interfaceFont(size: 13, weight: .medium)
                            .foregroundColor(Color.mimo.textPrimary)
                        TextField(L.t(AppLocalizationKey.locProviderNameExample), text: $name)
                            .zcodeTextFieldStyle()
                            .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locName)))
                        Text(L.t(AppLocalizationKey.locProviderNameOptional))
                            .interfaceFont(size: 10)
                            .foregroundColor(Color.mimo.textMuted)
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L.t(AppLocalizationKey.locBaseUrl))
                            .interfaceFont(size: 13, weight: .medium)
                            .foregroundColor(Color.mimo.textPrimary)
                        TextField(L.t(AppLocalizationKey.locApiEndpointURL), text: $url)
                            .zcodeTextFieldStyle()
                            .interfaceFont(size: 12, design: .monospaced)
                            .accessibilityLabel(Text(verbatim: L.t(AppLocalizationKey.locBaseUrl)))
                        if !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                           ProviderEndpointLogic.normalizedBaseURL(url) == nil {
                            Text(L.t(AppLocalizationKey.locInvalidEndpoint))
                                .interfaceFont(size: 10)
                                .foregroundColor(Color.mimo.error)
                        }
                    }
                    
                    if type != .acp && requiresAPIKey {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L.t(AppLocalizationKey.locAPIKeyPool))
                                .interfaceFont(size: 13, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                            APIKeyListEditorView(keys: $keys)
                        }
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L.t(AppLocalizationKey.locRequiresAPIKey), isOn: $requiresAPIKey)
                            .interfaceFont(size: 13, weight: .medium)
                        Text(L.t(AppLocalizationKey.locDisableForLocalModelsProvidersThatDontNeedAuthe))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                    }
                    
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle(L.t(AppLocalizationKey.locEnableToolCalling), isOn: $supportsTools)
                            .interfaceFont(size: 13, weight: .medium)
                        Text(L.t(AppLocalizationKey.locEnableFunctiontoolCallingSupportForThisProvider))
                            .interfaceFont(size: 11)
                            .foregroundColor(Color.mimo.textSecondary)
                    }
                    
                    if type == .acp {
                        VStack(alignment: .leading, spacing: 8) {
                            Toggle(L.t(AppLocalizationKey.locEnableACP), isOn: $acpEnabled)
                                .interfaceFont(size: 13, weight: .medium)
                            Text(L.t(AppLocalizationKey.locEnableAgentCoderProtocolForAutonomousCodingTask))
                                .interfaceFont(size: 11)
                                .foregroundColor(Color.mimo.textSecondary)
                        }
                    }
                    
                    if let result = testResult, let succeeded = testSucceeded {
                        ProviderConnectionResultBanner(message: result, succeeded: succeeded)
                    }
                }
                .padding(16)
            }
            
            Divider()
            
            HStack {
                Button(action: {
                    isTesting = true
                    Task {
                        let success = await appState.testProvider(
                            url: ProviderEndpointLogic.normalizedBaseURL(url) ?? url,
                            apiKey: ProviderAPIKeyListLogic.primary(from: keys),
                            type: type
                        )
                        await MainActor.run {
                            isTesting = false
                            testSucceeded = success
                            testResult = success ? L.t(AppLocalizationKey.locConnectionSuccess) : L.t(AppLocalizationKey.locConnectionFailed)
                        }
                    }
                }) {
                    if isTesting {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Text(L.t(AppLocalizationKey.locTestConnection))
                    }
                }
                .buttonStyle(.bordered)
                .disabled(ProviderEndpointLogic.normalizedBaseURL(url) == nil)
                .help(L.t(AppLocalizationKey.locTestConnection))
                
                Spacer()
                
                Button(L.t(AppLocalizationKey.locCancel)) {
                    isPresented = false
                }
                .buttonStyle(HandCursorButtonStyle())
                .foregroundColor(Color.mimo.textSecondary)
                .help(L.t(AppLocalizationKey.locCancel))
                
                Button(action: {
                    guard let normalizedURL = ProviderEndpointLogic.normalizedBaseURL(url) else { return }
                    let resolvedName = ProviderNameLogic.resolvedName(
                        name,
                        fallback: type.rawValue,
                        existing: appState.manageableProviderOptions.map(\.name)
                    )
                    let pool = ProviderAPIKeyListLogic.split(list: keys)
                    let provider = CustomProvider(
                        id: UUID().uuidString,
                        name: resolvedName,
                        type: type,
                        baseURL: normalizedURL,
                        apiKey: pool.primary,
                        isEnabled: true,
                        models: [],
                        supportsTools: supportsTools,
                        acpEnabled: acpEnabled,
                        requiresAPIKey: requiresAPIKey
                    )
                    appState.addCustomProvider(provider)
                    // Резервные ключи пула сохраняются сразу; первый ключ уже
                    // записан в `apiKey`.
                    if !pool.pool.isEmpty {
                        ProviderAPIKeyPoolStore.save(providerID: provider.id, pool: pool.pool)
                    }
                    isPresented = false
                    name = ""
                    url = ""
                    keys = []
                    requiresAPIKey = true
                }) {
                    Text(L.t(AppLocalizationKey.locAddProvider))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(ProviderEndpointLogic.normalizedBaseURL(url) == nil
                             ? Color.mimo.textMuted : Color.mimo.brand)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(HandCursorButtonStyle())
                .disabled(ProviderEndpointLogic.normalizedBaseURL(url) == nil)
                .help(L.t(AppLocalizationKey.locAddProvider1))
            }
            .padding(16)
        }
        .frame(width: 480, height: 600)
        .background(Color.mimo.background)
    }
}


private struct ProviderConnectionResultBanner: View {
    package let message: String
    package let succeeded: Bool

    package var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                .interfaceFont(size: 17, weight: .semibold)
                .foregroundColor(succeeded ? Color.mimo.success : Color.mimo.error)
            VStack(alignment: .leading, spacing: 2) {
                Text(succeeded ? "Connection verified" : "Connection failed")
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Text(message)
                    .interfaceFont(size: 11)
                    .foregroundColor(Color.mimo.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background((succeeded ? Color.mimo.success : Color.mimo.error).opacity(0.13))
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke((succeeded ? Color.mimo.success : Color.mimo.error).opacity(0.55), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .combine)
    }
}
