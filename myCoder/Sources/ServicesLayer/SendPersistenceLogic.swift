import Foundation

import MyCoderCore
import MyCoderStorage
package enum SendPersistenceLogic {
    /// - Input: выбранная сессия и путь workspace.
    /// - Output: true, если сессии нет, а проект есть.
    /// - What: решает, создавать ли сессию перед отправкой.
    /// - Dependencies: `hasProjectPath`.
    package static func shouldBootstrapSession(
        selectedSessionID: String?,
        workspacePath: String?
    ) -> Bool {
        selectedSessionID == nil && hasProjectPath(workspacePath)
    }

    /// - Input: выбранная сессия и путь workspace.
    /// - Output: true, если есть сессия или проект.
    /// - What: решает, сохранять ли стартовые сообщения.
    /// - Dependencies: `hasProjectPath`.
    package static func shouldPersistInitialMessages(
        selectedSessionID: String?,
        workspacePath: String?
    ) -> Bool {
        selectedSessionID != nil || hasProjectPath(workspacePath)
    }

    /// - Input: id из стора, выбранной и только что созданной сессии.
    /// - Output: id сессии для первого append или nil.
    /// - What: выбирает id сессии для стартовой записи из стора, выбранной или созданной.
    /// - Dependencies: нет.
    package static func sessionIDForInitialAppend(
        existingStoreSessionID: String?,
        selectedSessionID: String?,
        bootstrappedSessionID: String?
    ) -> String? {
        existingStoreSessionID ?? selectedSessionID ?? bootstrappedSessionID
    }

    /// - Input: путь или nil.
    /// - Output: true для непустого после trim пути.
    /// - What: общая проверка пути проекта.
    /// - Dependencies: нет.
    private static func hasProjectPath(_ path: String?) -> Bool {
        guard let path else { return false }
        return !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
