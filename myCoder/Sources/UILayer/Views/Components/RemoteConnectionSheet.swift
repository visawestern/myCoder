import SwiftUI
import AppKit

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
