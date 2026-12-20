import SwiftUI

import MyCoderCore
/// Цвет уровня здоровья провайдера.
extension ProviderHealthLevel {
    /// - Input: нет.
    /// - Output: цвет точки.
    /// - What: ok зелёный, лимит жёлтый, отказ красный, нет данных серый.
    /// - Dependencies: палитра `Color.mimo`.
    package var color: Color {
        switch self {
        case .ok: return Color.mimo.success
        case .warning: return Color.mimo.warning
        case .error: return Color.mimo.error
        case .unknown: return Color.mimo.textMuted
        }
    }
}

/// Точка здоровья провайдера (книга, п. 7.3): цвет и подсказка по последнему
/// ответу, а без ответов — прежний индикатор соединения.
package struct ProviderHealthDot: View {
    /// Сервисы окна; без них (вью вне окна) — только прежний индикатор.
    @Environment(AppEnvironment.self) private var environment: AppEnvironment?
    package let providerID: String
    /// Прежний индикатор, пока по провайдеру нет ответа (nil — не показывать).
    package let fallbackConnected: Bool?
    package var size: CGFloat = 8

    package init(providerID: String, fallbackConnected: Bool?, size: CGFloat = 8) {
        self.providerID = providerID
        self.fallbackConnected = fallbackConnected
        self.size = size
    }

    package var body: some View {
        let state = environment?.providerHealth.state(for: providerID)
        let level = ProviderHealthLogic.level(for: state)
        if level == .unknown, fallbackConnected == nil {
            EmptyView()
        } else {
            Circle()
                .fill(level == .unknown
                    ? (fallbackConnected == true ? Color.mimo.success : Color.mimo.error)
                    : level.color)
                .frame(width: size, height: size)
                .help(helpText(state: state))
        }
    }

    /// - Input: состояние провайдера.
    /// - Output: текст подсказки.
    /// - What: состояние по ответу, иначе соединение.
    /// - Dependencies: `ProviderHealthLogic.label`.
    private func helpText(state: ProviderHealthState?) -> String {
        if let state { return ProviderHealthLogic.label(for: state) }
        return fallbackConnected == true ? L.t(AppLocalizationKey.locConnected) : L.t(AppLocalizationKey.locDisconnected)
    }
}
