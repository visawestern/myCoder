import SwiftUI

/// Live quota accounting for one provider (directive 2026-11-13): which API
/// key is currently active and how much of the minute's allowance remains.
/// Reads `QuotaGate` state; refreshes when the view appears / provider changes.
package struct QuotaStatusView: View {
    package let providerID: String
    /// Гейт квот приложения (книга, п. 3.4).
    package let gate: QuotaGate
    @State private var activeKey: String?
    @State private var statuses: [QuotaScopeStatus] = []

    package var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let activeKey, !activeKey.isEmpty {
                Label(L.t("Active key: "), systemImage: "key.fill")
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                Text(shortKey(activeKey))
                    .interfaceFont(size: 10, design: .monospaced)
                    .foregroundColor(Color.mimo.success)
            }
            ForEach(statuses.prefix(6), id: \.scopeKey) { status in
                Text(render(status))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
            }
        }
        .onAppear(perform: refresh)
        .onChange(of: providerID) { _, _ in refresh() }
    }

    /// - Input: нет.
    /// - Output: нет.
    /// - What: в фоне читает снапшот квоты и активный ключ и обновляет состояние на main.
    /// - Dependencies: `QuotaGate`, `MainActor.run`.
    private func refresh() {
        Task {
            let snapshot = await gate.snapshot()
            let key = await gate.activeKey(for: providerID)
            await MainActor.run {
                statuses = snapshot.filter {
                    $0.kind == .provider ? $0.scopeKey == providerID
                        : ($0.kind == .model ? $0.scopeKey.contains(providerID) : true)
                }
                activeKey = key
            }
        }
    }

    /// - Input: `status` — статус квоты.
    /// - Output: строка вида «kind key: reset in Ns».
    /// - What: форматирует статус для UI.
    /// - Dependencies: `shortKey`.
    private func render(_ status: QuotaScopeStatus) -> String {
        "\(status.kind.rawValue) \(shortKey(status.scopeKey)): reset in \(status.resetSeconds)s"
    }

    /// - Input: ключ.
    /// - Output: хвост из 12 символов с «…» или ключ целиком.
    /// - What: сокращает длинный ключ.
    /// - Dependencies: нет.
    private func shortKey(_ key: String) -> String {
        key.count > 12 ? "…\(key.suffix(12))" : key
    }
}
