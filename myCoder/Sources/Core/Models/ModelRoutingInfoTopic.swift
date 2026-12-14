import Foundation

/// Тема карточки-пояснения в панели маршрутизации (S12, owner 2026-12-12).
///
/// Зачем: длинные пояснения под каждым пунктом занимали полэкрана. Теперь
/// панель только для настроек, а пояснение открывается по значку «i».
/// Тексты — английские ключи `L.t`, русский перевод в
/// `LocalizationRuntime.routingRussian`.
///
/// Вход: тема (режим, область, цепочка, журнал или роль).
/// Выход: иконка, заголовок и строки карточки.
/// Зависимости: `ModelRole`.
package enum ModelRoutingInfoTopic: Hashable {
    case mode
    case scope
    case chain
    case journal
    case role(ModelRole)

    /// Одна строка карточки: SF Symbol и английский ключ текста.
    package struct Line: Hashable {
        package let symbol: String
        package let text: String

        package init(symbol: String, text: String) {
            self.symbol = symbol
            self.text = text
        }
    }

    /// - Input: тема. - Output: SF Symbol заголовка.
    /// - What: крупная иконка карточки. - Dependencies: `ModelRole.symbolName`.
    package var symbol: String {
        switch self {
        case .mode: return "arrow.triangle.swap"
        case .scope: return "square.stack.3d.up"
        case .chain: return "point.3.connected.trianglepath.dotted"
        case .journal: return "list.bullet.rectangle"
        case .role(let role): return role.symbolName
        }
    }

    /// - Input: тема. - Output: английский ключ заголовка.
    /// - What: заголовок карточки. - Dependencies: `ModelRole.displayName`.
    package var title: String {
        switch self {
        case .mode: return "Routing mode"
        case .scope: return "Scope"
        case .chain: return "Turn chain"
        case .journal: return "Routing journal"
        case .role(let role): return role.displayName
        }
    }

    /// - Input: тема. - Output: строки карточки (иконка + ключ текста).
    /// - What: короткое пояснение «что, когда, какая модель».
    /// - Dependencies: `roleLines`.
    package var lines: [Line] {
        switch self {
        case .mode:
            return [
                Line(symbol: "cpu", text: "Single model: every step uses the model chosen in the composer."),
                Line(symbol: "point.3.connected.trianglepath.dotted",
                     text: "Per-role routes: each step of the chain gets its own provider and model."),
                Line(symbol: "arrow.uturn.backward",
                     text: "A role without its own model uses the main one."),
                Line(symbol: "lock.shield",
                     text: "No hidden fallback: if a role's model is unavailable, the turn stops with a clear error.")
            ]
        case .scope:
            return [
                Line(symbol: "folder", text: "Project: the routes apply to every chat in this project."),
                Line(symbol: "bubble.left", text: "Chat: the routes apply only to this chat and override the project.")
            ]
        case .chain:
            return [
                Line(symbol: "arrow.down",
                     text: "Steps of one turn in the current mode. Review and correction repeat up to 2 times.")
            ]
        case .journal:
            return [
                Line(symbol: "checkmark.circle",
                     text: "Shows which model ran each step of the last routed turn, with tokens and errors.")
            ]
        case .role(let role):
            return Self.roleLines(role)
        }
    }

    /// - Input: роль. - Output: три строки: что делает, когда, какая модель.
    /// - What: пояснение роли без «простыни» в самой панели.
    /// - Dependencies: нет.
    package static func roleLines(_ role: ModelRole) -> [Line] {
        let texts: (String, String, String)
        switch role {
        case .dispatch:
            texts = ("Reads your message and decides what kind of work it is.",
                     "Runs first in every turn.",
                     "A small fast model is enough.")
        case .planning:
            texts = ("Breaks the task into steps and sets acceptance criteria.",
                     "Runs in Build and Plan modes before any work.",
                     "Pick a model that reasons well.")
        case .research:
            texts = ("Gathers files, symbols and facts the task needs.",
                     "Runs after planning, before execution.",
                     "Needs tool calls; a fast model with a long context fits.")
        case .execution:
            texts = ("Edits code, runs tools and writes the working answer.",
                     "The main step of the turn.",
                     "Use your strongest coding model with tool calls.")
        case .review:
            texts = ("Checks the changes, tests and risks independently.",
                     "Runs after execution; findings go to correction.",
                     "A different model than execution catches more mistakes.")
        case .correction:
            texts = ("Fixes exactly what review found.",
                     "Runs only when review has findings, up to 2 cycles.",
                     "Usually the same model as execution.")
        case .compaction:
            texts = ("Summarizes long history so later calls fit the context.",
                     "Runs when the chat gets long or work is handed off.",
                     "A cheap model with a long context fits.")
        case .vision:
            texts = ("Reads images and screenshots, including text on them.",
                     "Runs only when you attach images and the main model can't see them.",
                     "Needs a model with the vision badge.")
        case .finalResponse:
            texts = ("Writes the answer you see from the work done, without inventing anything.",
                     "Runs last in every turn.",
                     "Pick a model that writes clearly in your language.")
        case .toolCall:
            texts = ("Writes one correct tool call when the working model only announced an action or broke the call format.",
                     "Runs only when that happens, inside execution and correction.",
                     "A free tool-call model fits, e.g. OpenRouter scaledown/toolcall:free.")
        }
        return [
            Line(symbol: "sparkles", text: texts.0),
            Line(symbol: "clock", text: texts.1),
            Line(symbol: "cpu", text: texts.2)
        ]
    }
}

extension ModelRole {
    /// - Input: роль. - Output: SF Symbol роли.
    /// - What: иконка роли в панели, карточке и схеме цепочки.
    /// - Dependencies: нет.
    package var symbolName: String {
        switch self {
        case .dispatch: return "arrow.triangle.branch"
        case .planning: return "list.bullet.clipboard"
        case .research: return "magnifyingglass"
        case .execution: return "hammer"
        case .review: return "checkmark.seal"
        case .correction: return "wrench.and.screwdriver"
        case .compaction: return "archivebox"
        case .vision: return "eye"
        case .finalResponse: return "text.bubble"
        case .toolCall: return "curlybraces"
        }
    }
}
