import SwiftUI

package struct StatusBarView: View {
    @EnvironmentObject package var appState: AppState
    private let isStreaming: Bool
    private let isLoading: Bool
    private let didEvaluateProviderConnection: ((Bool) -> Void)?

    /// - Input: turn indicators and an optional native acceptance probe.
    /// - Output: the status bar in the fixed workspace slot.
    /// - What: reports the connection value actually read by the rendered bar.
    /// - Dependencies: AppState.
    package init(isStreaming: Bool = false, isLoading: Bool = false,
                 didEvaluateProviderConnection: ((Bool) -> Void)? = nil) {
        self.isStreaming = isStreaming
        self.isLoading = isLoading
        self.didEvaluateProviderConnection = didEvaluateProviderConnection
    }

    /// Человеческое имя выбранного провайдера; UUID/endpoint — только в тултипе.
    private var selectedProviderLabel: String {
        if let provider = appState.customProviders.first(where: { $0.id == appState.selectedProviderID }),
           !provider.name.isEmpty { return provider.name }
        if let provider = appState.serverProviders.first(where: { $0.id == appState.selectedProviderID }),
           !provider.name.isEmpty { return provider.name }
        return endpointLabel
    }

    private var endpointLabel: String {
        ProviderConnectionStatusLogic.endpointLabel(
            selectedID: appState.selectedProviderID,
            serverProviderIDs: appState.serverProviders.map(\.id),
            serverConnected: appState.serverConnected,
            serverHost: appState.serverHost,
            serverPort: appState.serverPort
        )
    }

    private var providerTooltip: String {
        endpointLabel == selectedProviderLabel
            ? selectedProviderLabel
            : "\(selectedProviderLabel) · \(endpointLabel)"
    }
    
    package var body: some View {
        let connected = appState.selectedProviderConnected
        let _ = didEvaluateProviderConnection?(connected)
        HStack(spacing: 12) {
            // Состояние провайдера: точка, слово — в подсказке (книга, п. 7.3).
            ProviderHealthDot(
                providerID: appState.selectedProviderID,
                fallbackConnected: connected,
                language: appState.appLanguage
            )
            
            Rectangle()
                .fill(Color.mimo.border)
                .frame(width: 1, height: 12)
            
            if let displayModel = StatusBarModelLogic.displayModel(
                selectedModel: appState.selectedModel,
                effectiveModel: appState.effectiveSelectedModel()
            ) {
                HStack(spacing: 4) {
                    Image(systemName: "cpu")
                        .interfaceFont(size: 10)
                    Text(displayModel)
                        .interfaceFont(size: 11, design: .monospaced)
                }
                .foregroundColor(Color.mimo.textSecondary)
                .help(providerTooltip)
            }
            
            Rectangle()
                .fill(Color.mimo.border)
                .frame(width: 1, height: 12)
            
            HStack(spacing: 4) {
                if isStreaming {
                    ProgressView()
                        .scaleEffect(0.6)
                    Text(AppLocalization.string(.statusBarGenerating, language: appState.appLanguage))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.brand)
                } else if isLoading {
                    ProgressView()
                        .scaleEffect(0.6)
                    Text(AppLocalization.string(.statusBarProcessing, language: appState.appLanguage))
                        .interfaceFont(size: 11)
                        .foregroundColor(Color.mimo.textMuted)
                }
            }
            
            Spacer()
            
            if connected {
                HStack(spacing: 4) {
                    Image(systemName: "network")
                        .interfaceFont(size: 10)
                    Text(selectedProviderLabel)
                        .interfaceFont(size: 11, design: .monospaced)
                        .help(endpointLabel)
                }
                .foregroundColor(Color.mimo.textMuted)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(Color.mimo.surface)
        .overlay(
            Rectangle()
                .fill(Color.mimo.border)
                .frame(height: 1),
            alignment: .top
        )
        // A connected provider adds its label. Keep the workspace slot fixed so
        // that change cannot resize the chat panel above it.
        .frame(height: 24)
    }
}
