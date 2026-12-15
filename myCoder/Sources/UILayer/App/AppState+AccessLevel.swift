import Foundation

extension AppState {
    /// Уровень доступа, который применяется к ходу и к инструментам.
    ///
    /// - Input: нет (читает `accessLevel` и `effectiveContextMode`).
    /// - Output: эффективный уровень доступа.
    /// - What: в режиме оркестратора выбор в композере не действует, все
    ///   изменения одобряет оркестратор (owner 2026-12-13).
    /// - Dependencies: `AccessLevelPermissionLogic.effective`.
    package var effectiveAccessLevel: AccessLevel {
        AccessLevelPermissionLogic.effective(
            selected: accessLevel, contextMode: effectiveContextMode)
    }
}
