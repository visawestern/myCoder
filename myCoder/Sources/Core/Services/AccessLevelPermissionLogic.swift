import Foundation

package enum AccessLevelPermissionLogic {
    /// - Input: `level` — уровень доступа.
    /// - Output: права для сервера: инструмент → allow/ask.
    /// - What: маппит уровень на `edit`/`bash` и т.п.
    /// - Dependencies: `AccessLevel`.
    package static func permissionPatch(for level: AccessLevel) -> [String: String] {
        switch level {
        case .askBeforeChanges:
            return ["edit": "ask"]
        case .editAutomatically:
            // Every edit inside the project runs without a prompt, exactly
            // like Full access; leaving the project folder is an explicit
            // user decision (the local agent asks via external_directory).
            return ["edit": "allow", "external_directory": "ask"]
        case .fullAccess:
            return [
                "edit": "allow",
                "bash": "allow",
                "webfetch": "allow",
                "external_directory": "allow"
            ]
        }
    }

    /// - Input: `permission` — словарь прав или nil.
    /// - Output: соответствующий `AccessLevel`; askBeforeChanges по умолчанию.
    /// - What: обратный маппинг прав в уровень доступа.
    /// - Dependencies: `AccessLevel`.
    package static func accessLevel(from permission: [String: String]?) -> AccessLevel {
        guard let permission else { return .askBeforeChanges }
        let edit = permission["edit"]
        let bash = permission["bash"]
        if edit == "allow", bash == "allow" {
            return .fullAccess
        }
        if edit == "allow" {
            return .editAutomatically
        }
        return .askBeforeChanges
    }

    /// Уровень доступа, который реально применяется к ходу.
    ///
    /// - Input: выбранный в композере уровень и эффективный режим контекста.
    /// - Output: уровень для гейта инструментов и сервера.
    /// - What: в режиме оркестратора селектор доступа не действует (owner
    ///   2026-12-13): каждое изменение уходит на одобрение, а одобряет
    ///   оркестратор, следя за безопасностью. Поэтому уровень всегда
    ///   «спрашивать перед изменениями» — иначе «Полный доступ» пропускал
    ///   бы правки мимо оркестратора. Деструктивные команды и опасный git
    ///   по-прежнему идут на карточку пользователю (`isCriticalApproval`).
    /// - Dependencies: нет.
    package static func effective(selected: AccessLevel, contextMode: ContextMode) -> AccessLevel {
        contextMode == .orchestrator ? .askBeforeChanges : selected
    }
}
