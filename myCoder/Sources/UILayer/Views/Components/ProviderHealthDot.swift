import Foundation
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
    private let language: AppLanguage
    package var size: CGFloat = 8

    package init(providerID: String, fallbackConnected: Bool?, language: AppLanguage, size: CGFloat = 8) {
        self.providerID = providerID
        self.fallbackConnected = fallbackConnected
        self.language = language
        self.size = size
    }

    package var body: some View {
        let state = environment?.providerHealth.state(for: providerID)
        let level = ProviderHealthLogic.level(for: state)
        let now = Date()
        let dates = ProviderHealthLogic.tooltipRefreshDates(for: state, now: now)
        if level == .unknown, fallbackConnected == nil {
            EmptyView()
        } else if dates.isEmpty {
            indicator(level: level, state: state, now: now)
        } else {
            TimelineView(.explicit(dates)) { context in
                indicator(level: level, state: state, now: context.date)
            }
        }
    }

    /// - Input: provider status and the date of this presentation update.
    /// - Output: the existing provider dot with an up-to-date tooltip.
    /// - What: freshness does not write provider health or schedule a network check.
    /// - Dependencies: ProviderHealthLevel, helpText.
    private func indicator(level: ProviderHealthLevel, state: ProviderHealthState?, now: Date) -> some View {
        let label = helpText(state: state, now: now)
        return Circle()
            .fill(level == .unknown
                ? (fallbackConnected == true ? Color.mimo.success : Color.mimo.error)
                : level.color)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
            .background(HealthIndicatorLabel(label: label))
            .help(label)
    }

    /// - Input: состояние провайдера и момент обновления точки.
    /// - Output: текст подсказки.
    /// - What: состояние по ответу, иначе соединение.
    /// - Dependencies: `ProviderHealthLogic.label`.
    private func helpText(state: ProviderHealthState?, now: Date) -> String {
        if let state { return ProviderHealthLogic.label(for: state, now: now, language: language) }
        let key: AppLocalizationKey = fallbackConnected == true ? .locConnected : .locDisconnected
        return AppLocalization.string(key, language: language)
    }
}

/// AppKit can query the current label even while the SwiftUI host is offscreen.
private struct HealthIndicatorLabel: NSViewRepresentable {
    let label: String

    /// - Input: SwiftUI host context.
    /// - Output: an accessibility image behind the visible dot.
    /// - What: expose exactly one native element for the status indicator.
    /// - Dependencies: NSView, NSAccessibility.
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(label)
        return view
    }

    /// - Input: mounted label and SwiftUI context.
    /// - Output: the same element with current provider status.
    /// - What: refresh text on response, selection and expiry.
    /// - Dependencies: NSAccessibility.
    func updateNSView(_ view: NSView, context: Context) {
        view.setAccessibilityLabel(label)
    }
}
