import SwiftUI
import AppKit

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
