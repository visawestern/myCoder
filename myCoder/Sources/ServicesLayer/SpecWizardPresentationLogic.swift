import Foundation

import MyCoderCore
import MyCoderStorage
/// Когда на экране визард настройки проекта, а когда — чат.
///
/// Визард привязан к «чату-хозяину»: чату визарда нового проекта или чату,
/// поверх которого его явно открыли («Задачи проекта»). Показ вычисляется из
/// текущего выбора, поэтому любая навигация на другой чат его убирает, —
/// раньше визард держался флагом проекта и висел поверх любого его чата.
package enum SpecWizardPresentationLogic {
    /// - Input: открытый визард (`activePath`) и его чат-хозяин (`hostSessionID`,
    ///   nil — стартовый экран проекта); выбранные проект и чат.
    /// - Output: путь проекта, визард которого показать, или nil — показать чат.
    /// - What: визард виден, только пока выбран его проект и его чат-хозяин.
    /// - Dependencies: `ChatSession.normalizedPath`.
    package static func presentedPath(activePath: String?,
                              hostSessionID: String?,
                              selectedWorkspacePath: String?,
                              selectedSessionID: String?) -> String? {
        guard let activePath, let selectedWorkspacePath,
              ChatSession.normalizedPath(selectedWorkspacePath) == ChatSession.normalizedPath(activePath),
              selectedSessionID == hostSessionID else { return nil }
        return activePath
    }

    /// - Input: связи «проект → чат визарда» и проверка «визард не окончен».
    /// - Output: связи только незаконченных визардов.
    /// - Dependencies: нет (чистая функция).
    /// - What: оставляет только связи, чей визард ещё не окончен.
    package static func unfinishedChats(links: [String: String],
                                isUnfinished: (String) -> Bool) -> [String: String] {
        links.filter { isUnfinished($0.key) }
    }
}

/// Постоянная связь «проект → чат его визарда» (переживает перезапуск).
package enum WizardChatLinkStore {
    package static let defaultsKey = "com.mycoder.wizardChatLinks"

    /// - Input: хранилище настроек.
    /// - Output: связи «нормализованный путь проекта → id чата».
    /// - Dependencies: `UserDefaults`.
    /// - What: читает сохранённые связи «путь проекта → чат визарда».
    package static func links(defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    }

    /// Привязывает чат к визарду проекта (заменяет прежнюю связь проекта).
    ///
    /// - Input: путь проекта, id чата, хранилище.
    /// - Output: нет.
    /// - Dependencies: `UserDefaults`, `ChatSession.normalizedPath`.
    /// - Input: `projectPath` — String, `chatID` — String, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Привязывает чат к визарду проекта (заменяет прежнюю связь проекта).
    /// - Dependencies: `UserDefaults`, `ChatSession.normalizedPath`
    package static func link(projectPath: String, chatID: String, defaults: UserDefaults) {
        var all = links(defaults: defaults)
        all[ChatSession.normalizedPath(projectPath)] = chatID
        defaults.set(all, forKey: defaultsKey)
    }

    /// Снимает связь проекта (визард завершён).
    ///
    /// - Input: путь проекта, хранилище.
    /// - Output: нет.
    /// - Dependencies: `UserDefaults`.
    /// - Input: `projectPath` — String, `defaults` — UserDefaults
    /// - Output: нет
    /// - What: Снимает связь проекта (визард завершён).
    /// - Dependencies: `UserDefaults`, `ChatSession.normalizedPath`
    package static func remove(projectPath: String, defaults: UserDefaults) {
        var all = links(defaults: defaults)
        guard all.removeValue(forKey: ChatSession.normalizedPath(projectPath)) != nil else { return }
        defaults.set(all, forKey: defaultsKey)
    }

    /// Снимает связь, указывающую на чат (чат удалён).
    ///
    /// - Input: id чата, хранилище.
    /// - Output: путь проекта, у которого снята связь, или nil.
    /// - Dependencies: `UserDefaults`.
    @discardableResult
    /// - Input: `id` — String, `defaults` — UserDefaults
    /// - Output: String?
    /// - What: Снимает связь, указывающую на чат (чат удалён).
    /// - Dependencies: `UserDefaults`
    package static func removeChat(id: String, defaults: UserDefaults) -> String? {
        var all = links(defaults: defaults)
        guard let path = all.first(where: { $0.value == id })?.key else { return nil }
        all.removeValue(forKey: path)
        defaults.set(all, forKey: defaultsKey)
        return path
    }
}
