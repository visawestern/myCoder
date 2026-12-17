import Foundation

/// Профиль задачи для набора правил системного промпта (книга, п. 1.7).
///
/// Маленькая модель не может выполнить десятки несогласованных правил: ей
/// достаётся ядро и один профиль задачи. Большой модели — полный набор.
package enum PromptTaskProfile: String, CaseIterable, Sendable {
    case createArtifact
    case editCode
    case research
    case review
    case explain
    case other

    /// - Input: интент запроса.
    /// - Output: профиль задачи.
    /// - What: исследование/ревью/объяснение отдельны; всё «сделай» → правка.
    /// - Dependencies: `LocalQueryIntent`.
    package static func from(intent: LocalQueryIntent) -> PromptTaskProfile {
        switch intent {
        case .research: return .research
        case .review: return .review
        case .explain: return .explain
        case .fix, .refactor, .test, .add: return .editCode
        case .other: return .other
        }
    }
}

/// Размер модели по окну контекста: маленькой модели нужен короткий промпт.
package enum PromptSizeClass: String, CaseIterable, Sendable {
    case small
    case large

    /// Порог «маленькой» модели: 32 000 токенов окна контекста.
    package static let smallContextLimit = 32_000

    /// - Input: окно контекста (0 = неизвестно).
    /// - Output: класс размера.
    /// - What: неизвестное окно считаем большой моделью (полный набор).
    /// - Dependencies: нет.
    package static func from(contextLimitTokens: Int) -> PromptSizeClass {
        contextLimitTokens > 0 && contextLimitTokens <= smallContextLimit ? .small : .large
    }
}

/// Как модель ведёт себя с вопросами пользователю (книга, п. 1.7): «спроси
/// при неопределённости» и «работай автономно» не отправляются вместе.
package enum PromptInteractionMode: String, Codable, CaseIterable, Sendable {
    case askWhenUncertain
    case autonomous

    /// Строка о вопросах для этого режима (ровно одна).
    package var questionsRule: String {
        switch self {
        case .askWhenUncertain:
            return "Ask the user before acting when uncertainty is above 10% or a choice changes the work; offer options."
        case .autonomous:
            return "Work autonomously: make the reasonable choice yourself and do not stop for questions unless you are blocked."
        }
    }

    /// Противоположный режим (для UI-переключателя).
    package var toggled: PromptInteractionMode {
        self == .askWhenUncertain ? .autonomous : .askWhenUncertain
    }

    /// Строка о стиле работы, согласованная с режимом (ровно одна).
    package var conductLine: String {
        switch self {
        case .askWhenUncertain:
            return "State the main point first; never claim a result before its tool result; ask the user when a choice changes the work; never bypass host safety gates."
        case .autonomous:
            return "Work autonomously; state the main point first; never claim a result before its tool result; report remaining gaps; never bypass host safety gates."
        }
    }
}

/// Бюджет правил системного промпта (книга, п. 1.7).
package enum PromptRuleBudgetLogic {
    /// Сколько строк-процедур получает маленькая модель (ядро + профиль).
    package static let smallMaxInstructions = 3
    /// Сколько получает большая.
    package static let largeMaxInstructions = 6

    /// - Input: размер модели.
    /// - Output: потолок строк-процедур.
    /// - What: у маленькой модели набор короче вдвое.
    /// - Dependencies: нет.
    package static func maxInstructions(size: PromptSizeClass) -> Int {
        size == .small ? smallMaxInstructions : largeMaxInstructions
    }

    /// - Input: строки-процедуры и размер модели.
    /// - Output: строки в исходном порядке без дублей в пределах потолка.
    /// - What: маленькая модель получает только первые (ядро) строки.
    /// - Dependencies: `maxInstructions`.
    package static func bounded(_ rules: [String], size: PromptSizeClass) -> [String] {
        var seen = Set<String>()
        return rules.filter { seen.insert($0).inserted }
            .prefix(maxInstructions(size: size)).map { $0 }
    }

    /// Пары правил, которые нельзя отправлять вместе: маркеры каждой стороны
    /// (книга, п. 1.7). Сейчас это «спроси пользователя» и «работай автономно».
    package static let contradictoryMarkers: [(String, String)] = [
        ("ask the user before acting", "work autonomously"),
    ]

    /// - Input: набор правил.
    /// - Output: найденные противоречия (маркеры пары).
    /// - What: проверяет, что обе стороны пары присутствуют одновременно.
    /// - Dependencies: `contradictoryMarkers`.
    package static func contradictions(in rules: [String]) -> [(String, String)] {
        let text = rules.joined(separator: "\n").lowercased()
        return contradictoryMarkers.filter { text.contains($0.0) && text.contains($0.1) }
    }

    /// - Input: режим взаимодействия.
    /// - Output: маркеры строк, которые в этом режиме не отправляются.
    /// - What: «спроси» и «автономно» взаимоисключающие (книга, п. 1.7).
    /// - Dependencies: `PromptInteractionMode`.
    package static func markersToDrop(for mode: PromptInteractionMode) -> [String] {
        switch mode {
        case .askWhenUncertain: return ["work autonomously"]
        case .autonomous: return ["ask all questions interactively", "ask the user before acting"]
        }
    }
}
