import Foundation

/// Режим контекста в состоянии приложения (директива 2026-12-05).
///
/// Хранимые свойства режима живут в `AppState.swift`; здесь — проекции режима
/// и выбор режима: гейт на внутреннюю модель, чтобы нерабочий режим нельзя
/// было выбрать.
extension AppState {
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

    /// - Input: нет — читает `selectedSession` и сохранённый глобальный дефолт.
    /// - Output: нет — `contextMode` выставлен в режим сессии или дефолт.
    /// - What: каждый чат помнит свой режим контекста (директива
    ///   2026-12-05): при выборе чата применяется его сохранённый режим;
    ///   без него — глобальный дефолт из UserDefaults (миграция легаси).
    ///   Запись глобального дефолта при этом подавляется флагом.
    /// - Dependencies: `ContextModeLogic.migrated`.
    package func applyContextModeForSelectedSession() {
        // Выбранная сессия могла быть stale-копией без raw (восстановление
        // при запуске): тогда режим берётся из свежезагруженного списка.
        let loadedRaw = selectedSession.flatMap { selected in
            sessions.first(where: { $0.id == selected.id })?.contextModeRaw
        }
        let target = ContextModeLogic.resolved(
            sessionRaw: selectedSession?.contextModeRaw,
            loadedRaw: loadedRaw,
            stored: defaults.string(forKey: ContextMode.storageKey),
            legacyPointContext: defaults.object(forKey: "com.mycoder.pointContextEnabled") as? Bool ?? true)
        applyingContextModeFromSession = true
        contextMode = target
        applyingContextModeFromSession = false
    }

    /// - Input: нет — выбранная сессия и текущий `contextMode`.
    /// - Output: нет — режим записан в копию сессии, массив и БД.
    /// - What: вызывается из didSet `contextMode` при пользовательском
    ///   изменении; зеркалит `setCurrentSessionGoal`.
    /// - Dependencies: `DatabaseBridge.setSessionContextMode`.
    package func persistContextModeToSelectedSession() {
        guard var session = selectedSession else { return }
        session.contextModeRaw = contextMode.rawValue
        selectedSession = session
        if let idx = sessions.firstIndex(where: { $0.id == session.id }) {
            sessions[idx].contextModeRaw = contextMode.rawValue
        }
        databaseBridge.setSessionContextMode(sessionId: session.id, modeRaw: contextMode.rawValue)
    }
}
