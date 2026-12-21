import SwiftUI

/// Agent settings: context modes (normal / point / orchestrator) and the
/// orchestrator's intake limits. Split out of Indexing (owner directive
/// 2026-12-14: the orchestrator must not live in the indexing section);
/// the stored settings and their defaults are unchanged.
package struct AgentSettingsView: View {
    @EnvironmentObject package var appState: AppState
    /// B3: the banner must disappear the moment a model is assigned, so the
    /// store is observed, not read once.
    /// Модели внутренних запросов (`@Observable`: баннер реагирует на список).
    private var internalModelStore: InternalModelStore { appState.environment.internalModels }

    /// Orchestrator intake limits (optional settings with clamped defaults).
    private var limits: ExpectedTaskLimits {
        ExpectedTaskLimits.resolved(
            maxParallel: appState.settings.expectedTaskMaxParallel,
            maxPerChat: appState.settings.expectedTaskMaxPerChat,
            verifyRequired: appState.settings.expectedTaskVerifyRequired
        )
    }

    private var maxParallelBinding: Binding<Int> {
        Binding(
            get: { limits.maxParallel },
            set: { newValue in appState.updateSettings { $0.expectedTaskMaxParallel = newValue } }
        )
    }

    private var maxPerChatBinding: Binding<Int> {
        Binding(
            get: { limits.maxPerChat },
            set: { newValue in appState.updateSettings { $0.expectedTaskMaxPerChat = newValue } }
        )
    }

    private var verifyRequiredBinding: Binding<Bool> {
        Binding(
            get: { limits.verifyRequired },
            set: { newValue in appState.updateSettings { $0.expectedTaskVerifyRequired = newValue } }
        )
    }

    private var worktreeWorkersBinding: Binding<Bool> {
        Binding(
            get: { WorktreeWorkerSettingsLogic.resolved(
                enabled: appState.settings.workerWorktreesEnabled) },
            set: { newValue in appState.updateSettings { $0.workerWorktreesEnabled = newValue } }
        )
    }

    /// - Input: `mode` — кандидат режима контекста.
    /// - Output: привязка тумблера режима.
    /// - What: включённая строка = активный режим; выключение точечного или
    ///   оркестратора возвращает обычный режим. Запись без внутренней модели
    ///   отклоняется `selectContextMode`.
    /// - Dependencies: `ContextModeLogic`, `AppState`.
    private func binding(for mode: ContextMode) -> Binding<Bool> {
        Binding(
            get: { appState.contextMode == mode },
            set: { isOn in
                if isOn {
                    _ = appState.selectContextMode(mode)
                } else if appState.contextMode == mode {
                    appState.contextMode = .normal
                }
            }
        )
    }

    /// - Input: `mode` — режим контекста.
    /// - Output: подпись строки настроек на языке интерфейса.
    /// - What: три режима из директивы владельца 2026-12-05.
    /// - Dependencies: таблица локализации.
    private func title(for mode: ContextMode) -> String {
        switch mode {
        case .normal: return L.t(AppLocalizationKey.locContextModeNormal)
        case .pointContext: return L.t(AppLocalizationKey.locPointContext)
        case .orchestrator: return L.t(AppLocalizationKey.locContextModeOrchestrator)
        }
    }

    /// - Input: `mode` — режим контекста.
    /// - Output: описание строки настроек.
    /// - What: объясняет, кто собирает контекст и кто ведёт ход.
    /// - Dependencies: таблица локализации.
    private func description(for mode: ContextMode) -> String {
        switch mode {
        case .normal: return L.t(AppLocalizationKey.locContextModeNormalDescription)
        case .pointContext: return L.t(AppLocalizationKey.locPointContextDescription)
        case .orchestrator: return L.t(AppLocalizationKey.locContextModeOrchestratorDescription)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Text(L.t(AppLocalizationKey.settingsTabAgent))
                .interfaceFont(size: 24, weight: .bold)
                .foregroundColor(Color.mimo.textPrimary)

            SettingsCard {
                // Три режима контекста (директива 2026-12-05): обычный,
                // точечный, оркестратор. Точечный сам включает внутреннюю
                // модель, поэтому отдельного переключателя планировщика
                // больше нет; без модели точечный и оркестратор недоступны.
                ForEach(ContextMode.allCases, id: \.self) { mode in
                    Toggle(isOn: binding(for: mode)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(title(for: mode))
                                .interfaceFont(size: 13, weight: .medium)
                                .foregroundColor(Color.mimo.textPrimary)
                            Text(description(for: mode))
                                .interfaceFont(size: 11)
                                .foregroundColor(Color.mimo.textMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.switch)
                    .disabled(ContextModeLogic.requiresInternalModel(mode)
                        && internalModelStore.models.isEmpty
                        && appState.contextMode != mode)
                }

                // Лимиты интейка оркестратора: сколько директив может идти
                // параллельно и сколько задач держать на чат. Значение —
                // текстовым полем между кнопками −/+ (owner 2026-12-14).
                SettingsNumberRow(
                    title: L.t(AppLocalizationKey.locExpectedTaskMaxParallel),
                    value: maxParallelBinding, range: 1...5)
                SettingsNumberRow(
                    title: L.t(AppLocalizationKey.locExpectedTaskMaxPerChat),
                    value: maxPerChatBinding, range: 1...50)
                SettingsToggleRow(
                    title: L.t(AppLocalizationKey.locExpectedTaskVerifyRequired),
                    description: L.t(AppLocalizationKey.locExpectedTaskVerifyRequiredDescription),
                    isOn: verifyRequiredBinding
                )
                SettingsToggleRow(
                    title: L.t(AppLocalizationKey.locWorkerWorktreesEnabled),
                    description: L.t(AppLocalizationKey.locWorkerWorktreesEnabledDescription),
                    isOn: worktreeWorkersBinding
                )

                if let notice = appState.internalModelOnboardingNotice {
                    internalModelBanner(notice)
                }
            }
        }
    }

    /// - Input: visible notice and its labels.
    /// - Output: the localized onboarding banner.
    /// - What: renders the current notice and uses its provider-settings action.
    /// - Dependencies: AppState.
    private func internalModelBanner(_ notice: InternalModelOnboardingNotice) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(Color.mimo.warning)
                .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(L.t(notice.title))
                    .interfaceFont(size: 12, weight: .semibold)
                    .foregroundColor(Color.mimo.textPrimary)
                Text(L.t(notice.message))
                    .interfaceFont(size: 10)
                    .foregroundColor(Color.mimo.textMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                appState.openInternalModelProviderSettings()
            } label: {
                Text(L.t(notice.action))
                    .interfaceFont(size: 11, weight: .medium)
                    .foregroundColor(Color.mimo.brand)
            }
            .buttonStyle(HandCursorButtonStyle())
            .help(L.t(notice.action))
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.mimo.warning.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.mimo.warning.opacity(0.4), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
