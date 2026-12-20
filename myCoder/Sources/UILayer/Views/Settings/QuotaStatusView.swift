import Foundation
import SwiftUI

/// The selected provider's local accounting window. The provider card cannot
/// attribute shared model and key windows to this provider.
package struct QuotaStatusView: View {
    package let providerID: String
    package let gate: QuotaGate

    @State private var presentation = ProviderQuotaCardPresentation()

    package var body: some View {
        let scope = ProviderQuotaCardPresentation.Scope(providerID: providerID, gate: gate)
        VStack(alignment: .leading, spacing: 4) {
            if let window = presentation.window(for: scope, now: Date()) {
                let expiration = window.expiresAt.formatted(date: .omitted, time: .standard)
                Text(L.t(AppLocalizationKey.locLocalQuotaWindowUntil, expiration))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
        .task(id: scope) { await refresh(for: scope) }
    }

    /// - Input: identity captured by the current card task.
    /// - Output: none.
    /// - What: reads one provider scope and clears it once when it expires.
    /// - Dependencies: `ProviderQuotaCardPresentation`, `QuotaGate.providerQuotaWindow`.
    @MainActor
    private func refresh(for scope: ProviderQuotaCardPresentation.Scope) async {
        guard !Task.isCancelled else { return }
        let refresh = presentation.begin(scope)
        let window = await gate.providerQuotaWindow(for: scope.providerID)
        guard !Task.isCancelled,
              let remaining = presentation.receive(window, for: refresh, now: Date()) else { return }
        guard await ProviderQuotaCardPresentation.waitForExpiry(after: remaining), !Task.isCancelled else { return }
        presentation.expire(refresh)
    }
}
