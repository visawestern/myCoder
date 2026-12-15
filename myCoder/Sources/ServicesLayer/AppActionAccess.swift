import Foundation

import MyCoderCore
import MyCoderStorage
/// Уровень доступа действия API по каналу вызова (Phase 4.1).
///
/// Remote-канал (запечатанные вызовы удалённого пульта) раньше диспатчил
/// любое действие роутера. Теперь DENY BY DEFAULT: без явной классификации
/// действие удалённо недоступно; необратимое и одобрения требуют явный
/// `confirm=true` в параметрах. Локальный API-канал не ограничен.
package enum ActionAccessLevel: String, Sendable {
    case remoteAllowed
    case localOnly
    case confirmationRequired
}

/// Канал вызова действия: локальный HTTP API или запечатанный remote.
package enum ActionCallSource: Sendable {
    case local
    case remote
}

package enum AppActionAccessPolicy {

    package enum Decision: Equatable {
        case allow
        case deny(reason: String)
    }

    /// Чтения и статусы, разрешённые удалённому пульту.
    /// `wizard.state`/`wizard.node.status` ЗДЕСЬ НЕТ (F-R6-3): они открывают/
    /// создают БД проекта по произвольному пути и мутируют состояние мастера —
    /// удалённо это утечка чужих драфтов и запись в любой каталог.
    package static let remoteAllowedActions: Set<String> = [
        "app.state", "project.list", "project.state",
        "session.list", "session.draft",
        "approval.list", "provider.list", "model.list", "internalModel.list",
        "git.refresh", "ui.tree", "ui.screenshot", "ui.screenshots.list",
        "ui.rightClick", "ui.menu", "ui.menuClick",
        "remote.state", "remote.screenshot",
        "goal.state", "goal.list", "ceo.state", "tabs.state", "ui.titlebar",
    ]

    /// Необратимое и одобрения: удалённо — только с confirm=true.
    package static let confirmationActions: Set<String> = [
        "session.delete", "goal.delete", "internalModel.remove",
        "git.push", "git.pr.create", "remote.token",
        "chat.rollback", "context.compaction.rollback",
        "toolApproval.resolve", "ceo.approval.resolve", "question.answer",
    ]

    /// - Input: имя действия.
    /// - Output: уровень доступа; всё неклассифицированное — localOnly.
    /// - What: единая таблица классификации поверх каталога роутера.
    /// - Dependencies: none.
    package static func level(forAction name: String) -> ActionAccessLevel {
        if remoteAllowedActions.contains(name) { return .remoteAllowed }
        if confirmationActions.contains(name) { return .confirmationRequired }
        return .localOnly
    }

    /// - Input: каталог действий (словари с name/access).
    /// - Output: `[actionName: level]`; отсутствующий access выводится из таблицы классификации.
    /// - What: строит карту уровней для проверки до диспетча.
    /// - Dependencies: none.
    package static func levelsByAction(catalog: [[String: Any]]) -> [String: ActionAccessLevel] {
        var result: [String: ActionAccessLevel] = [:]
        for entry in catalog {
            guard let name = entry["name"] as? String else { continue }
            if let raw = entry["access"] as? String, let level = ActionAccessLevel(rawValue: raw) {
                result[name] = level
            } else {
                result[name] = level(forAction: name)
            }
        }
        return result
    }

    /// - Input: действие, канал, параметры, карта уровней.
    /// - Output: allow/deny с причиной для remote-отказа.
    /// - What: локальный канал — всегда allow; remote — по уровню действия, confirmation — только с confirm=true; неизвестное действие удалённо отклоняется.
    /// - Dependencies: none.
    package static func decision(action: String,
                         source: ActionCallSource,
                         params: [String: Any],
                         levels: [String: ActionAccessLevel]) -> Decision {
        switch source {
        case .local:
            return .allow
        case .remote:
            switch levels[action] ?? .localOnly {
            case .remoteAllowed:
                return .allow
            case .localOnly:
                return .deny(reason: "remote access denied for \(action): this action is local-only")
            case .confirmationRequired:
                return hasConfirmation(params)
                    ? .allow
                    : .deny(reason: "remote access denied for \(action): confirmation required (pass confirm=true)")
            }
        }
    }

    /// - Input: параметры вызова.
    /// - Output: true при явном confirm=true (bool или строка "true").
    /// - What: единая проверка флага подтверждения для confirmation-действий.
    /// - Dependencies: none.
    package static func hasConfirmation(_ params: [String: Any]) -> Bool {
        if let flag = params["confirm"] as? Bool, flag { return true }
        if let text = params["confirm"] as? String, text.lowercased() == "true" { return true }
        return false
    }
}
