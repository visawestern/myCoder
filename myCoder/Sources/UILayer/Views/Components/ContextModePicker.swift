import SwiftUI

/// Двойной токен переключения режима контекста в поле ввода.
///
/// - Input: env `AppState`; выбранный режим — `appState.contextMode`;
///   наличие внутренней модели — `InternalModelStore.shared`.
/// - Output: компактная кнопка с меню трёх режимов.
/// - What: пользователь переключает режим прямо в чате, а не в настройках.
///   Точечный контекст и оркестратор требуют внутреннюю модель: без неё
///   пункт меню отключён и ведёт в назначение модели вместо тихой деградации.
/// - Dependencies: `ContextModeLogic`, `InternalModelStore`, `AppState`.
package struct ContextModePicker: View {
    @EnvironmentObject package var appState: AppState
    /// Модели внутренних запросов приложения (`@Observable`).
    private var internalModels: InternalModelStore { appState.environment.internalModels }

    /// - Input: нет.
    /// - Output: символ SF Symbol по режиму.
    /// - What: обычный — `text.bubble`, точечный — `scope`,
    ///   оркестратор — `ladybug`.
    /// - Dependencies: `AppState.effectiveContextMode`.
    private var symbol: String {
        switch appState.effectiveContextMode {
        case .normal: return "text.bubble"
        case .pointContext: return "scope"
        case .orchestrator: return "ladybug"
        }
    }

    /// - Input: `mode` — кандидат режима.
    /// - Output: подпись пункта меню на языке интерфейса.
    /// - What: подписи дублируют названия из директивы владельца.
    /// - Dependencies: нет.
    private func title(_ mode: ContextMode) -> String {
        switch mode {
        case .normal: return L.t(AppLocalizationKey.locContextModeNormal)
        case .pointContext: return L.t(AppLocalizationKey.locPointContext)
        case .orchestrator: return L.t(AppLocalizationKey.locContextModeOrchestrator)
        }
    }

    /// - Input: нет.
    /// - Output: тело кнопки с Menu.
    /// - What: выбранный режим подсвечен; режимы без внутренней модели
    ///   отключены и ведут к назначению модели.
    /// - Dependencies: `InternalModelStore.shared`, `AppState.selectContextMode`.
    package var body: some View {
        Menu {
            ForEach(ContextMode.allCases, id: \.self) { mode in
                Button {
                    if mode == .normal {
                        appState.contextMode = .normal
                    } else if internalModels.models.isEmpty {
                        appState.showSettings = true
                        appState.settingsTab = .providers
                    } else {
                        _ = appState.selectContextMode(mode)
                    }
                } label: {
                    if appState.contextMode == mode {
                        Label(title(mode), systemImage: "checkmark")
                    } else {
                        Text(title(mode))
                    }
                }
                .disabled(false)
            }
            if internalModels.models.isEmpty {
                Divider()
                Text(L.t(AppLocalizationKey.locPlannerNoInternalModelTitle))
            }
        } label: {
            Image(systemName: symbol)
                .interfaceFont(size: 11)
                .foregroundColor(appState.effectiveContextMode == .normal
                    ? Color.mimo.textMuted : Color.mimo.brand)
                .padding(5)
                .background(Color.mimo.surface.opacity(0.85))
                .clipShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help(title(appState.contextMode))
    }
}
