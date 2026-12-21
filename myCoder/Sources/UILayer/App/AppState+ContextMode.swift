import Foundation

/// One settings notice rendered only when a saved context mode has no worker model.
package struct InternalModelOnboardingNotice {
    package let title: AppLocalizationKey
    package let message: AppLocalizationKey
    package let action: AppLocalizationKey
}

/// Режим контекста в состоянии приложения (директива 2026-12-05).
///
/// В чате режим принадлежит его записи, без чата читается сохранённый дефолт.
extension AppState {
    package var contextMode: ContextMode {
        get {
            if let raw = sessionRecords.selected?.contextModeRaw, let mode = ContextMode(rawValue: raw) {
                return mode
            }
            return preferences.inheritedContextMode(defaults: defaults)
        }
        set {
            let sessionID = sessionRecords.selectedID
            if let sessionID {
                databaseBridge.setSessionContextMode(sessionId: sessionID, modeRaw: newValue.rawValue)
            }
            preferences.rememberContextMode(newValue, defaults: defaults) {
                guard let sessionID else { return }
                updateSessionRecord(id: sessionID) { $0.contextModeRaw = newValue.rawValue }
            }
        }
    }

    /// Reads the same window-owned model list as the context-mode controls.
    package var internalModelOnboardingNotice: InternalModelOnboardingNotice? {
        guard ContextModeLogic.requiresInternalModel(contextMode),
              environment.internalModels.models.isEmpty else { return nil }
        return InternalModelOnboardingNotice(
            title: .locPlannerNoInternalModelTitle,
            message: .locPlannerNoInternalModelBody,
            action: .locAddInternalModel
        )
    }

    /// - Input: none; called by the onboarding action in agent settings.
    /// - Output: the current settings sheet points to the providers tab.
    /// - What: opens provider settings without changing the mode or assigned models.
    /// - Dependencies: PresentationState.
    package func openInternalModelProviderSettings() {
        showSettings = true
        settingsTab = .providers
    }

    /// Режим, который реально применяется к ходу. Без назначенной внутренней
    /// модели точечный и оркестратор не работают (собирать контекст некому),
    /// поэтому ход идёт как обычный, а UI требует назначить модель.
    package var effectiveContextMode: ContextMode {
        ContextModeLogic.effectiveMode(
            selected: contextMode,
            hasInternalModel: !environment.internalModels.models.isEmpty)
    }

    /// Сбор точечного контекста перед отправкой. Чтение — из эффективного
    /// режима; запись оставлена для старых вызовов/тестов и переводится в
    /// режим (`false` → обычный, `true` → точечный).
    package var isPointContextEnabled: Bool {
        get { ContextModeLogic.collectsPointContext(effectiveContextMode) }
        set {
            if !newValue {
                contextMode = .normal
            } else if contextMode == .normal {
                contextMode = .pointContext
            }
        }
    }

    /// Внутренняя модель планирует запрос. Больше не отдельный переключатель:
    /// точечный режим и оркестратор включают её сами.
    package var isLocalQueryPlannerEnabled: Bool {
        get { ContextModeLogic.usesInternalPlanner(effectiveContextMode) }
        set {
            if !newValue {
                contextMode = .normal
            } else if contextMode == .normal {
                contextMode = .pointContext
            }
        }
    }

    /// Разбор «адвоката дьявола» после каждого ответа — только оркестратор.
    package var runsDevilsAdvocate: Bool {
        ContextModeLogic.runsDevilsAdvocate(effectiveContextMode)
    }


    /// - Input: `mode` — режим, который просит пользователь.
    /// - Output: true, если режим применён; false, если ему не хватает
    ///   внутренней модели и выбор отклонён.
    /// - What: не даёт выбрать нерабочий режим — вместо тихой деградации
    ///   пользователь сначала назначает внутреннюю модель.
    /// - Dependencies: `ContextModeLogic.canSelect`, `InternalModelStore`.
    @discardableResult
    package func selectContextMode(_ mode: ContextMode) -> Bool {
        guard ContextModeLogic.canSelect(
            mode, hasInternalModel: !environment.internalModels.models.isEmpty) else { return false }
        contextMode = mode
        return true
    }

}
