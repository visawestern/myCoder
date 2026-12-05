import Foundation

/// Режим контекста в состоянии приложения (директива 2026-12-05).
///
/// Хранимые свойства режима живут в `AppState.swift`; здесь — выбор режима:
/// гейт на внутреннюю модель, чтобы нерабочий режим нельзя было выбрать.
extension AppState {

    /// - Input: `mode` — режим, который просит пользователь.
    /// - Output: true, если режим применён; false, если ему не хватает
    ///   внутренней модели и выбор отклонён.
    /// - What: не даёт выбрать нерабочий режим — вместо тихой деградации
    ///   пользователь сначала назначает внутреннюю модель.
    /// - Dependencies: `ContextModeLogic.canSelect`, `InternalModelStore`.
    @discardableResult
    func selectContextMode(_ mode: ContextMode) -> Bool {
        guard ContextModeLogic.canSelect(
            mode, hasInternalModel: !InternalModelStore.shared.models.isEmpty) else { return false }
        contextMode = mode
        return true
    }
}
