import SwiftUI
import AppKit

@MainActor
package struct SendStopButton: View {
    package let isLoading: Bool
    package let canSend: Bool
    package let onSend: () -> Void
    package let onStop: () -> Void
    /// Round 8 P1: human-readable reason the send is blocked (shown as a
    /// tooltip and via the icon color) instead of a silent no-op button.
    package var disabledReason: String? = nil
    package var appearance: PassiveRenderAppearance? = nil
    package var controlReceipt: MountedControlReceiptPort? = nil

    private var brand: Color { appearance?.color(\.brand) ?? Color.mimo.brand }
    private var muted: Color { appearance?.color(\.textMuted) ?? Color.mimo.textMuted }
    private var error: Color { Color.mimo.error }

    package var body: some View {
        if isLoading {
            // While the model works the composer keeps a queue action so the
            // user can add follow-up messages instead of being blocked.
            HStack(spacing: 6) {
                Button(action: onSend) {
                    ZStack(alignment: .bottomTrailing) {
                        Image(systemName: "arrow.up.circle.fill")
                            .interfaceFont(size: 24)
                            .foregroundColor(canSend ? brand : muted)
                        Image(systemName: "plus")
                            .interfaceFont(size: 8, weight: .bold)
                            .foregroundColor(brand)
                            .offset(x: 3, y: 3)
                    }
                }
                .mountedControlButtonStyle("composer.queue", port: controlReceipt)
                .disabled(!canSend)
                .help(canSend
                    ? (appearance?.text(.locQueueMessage) ?? L.t(AppLocalizationKey.locQueueMessage))
                    : (disabledReason ?? appearance?.text(.locSendMessage) ?? L.t(AppLocalizationKey.locSendMessage)))

                Button(action: onStop) {
                    Image(systemName: "stop.circle.fill")
                        .interfaceFont(size: 24)
                        .foregroundColor(error)
                }
                .mountedControlButtonStyle("composer.stop", port: controlReceipt)
                .help(appearance?.text(.locStopGeneration) ?? L.t(AppLocalizationKey.locStopGeneration))
            }
        } else {
            Button(action: onSend) {
                Image(systemName: "arrow.up.circle.fill")
                    .interfaceFont(size: 24)
                    .foregroundColor(
                        canSend ? brand : (disabledReason != nil ? error : muted)
                    )
            }
            .mountedControlButtonStyle("composer.send", port: controlReceipt)
            .disabled(!canSend)
            .help(disabledReason ?? appearance?.text(.locSendMessage) ?? L.t(AppLocalizationKey.locSendMessage))
        }
    }
}
