import Foundation
import MyCoderCore

/// Режим контекста чата в мосте БД (вынесен из DatabaseBridge.swift —
/// лимит 600 строк файла).
extension DatabaseBridge {

    /// - Input: `id` — сессия; `modeRaw` — `ContextMode.rawValue` или nil.
    /// - Output: нет — режим записан в программную БД (best effort, как goal).
    /// - What: мост к `DatabaseManager.setSessionContextMode` для сброса режима чата.
    /// - Dependencies: `DatabaseManager.setSessionContextMode`.
    package func setSessionContextMode(sessionId id: String, modeRaw: String?) {
        do {
            try db.setSessionContextMode(sessionId: id, modeRaw: modeRaw)
        } catch {
           AppLog.append("❌ Failed to persist session context mode: \(error)")
        }
    }
}
