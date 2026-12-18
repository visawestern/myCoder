import Foundation

import MyCoderCore

/// Оценки совпадения для SmartElementFinder: элемент против описания,
/// уверенность классификации и вес каждого типа элемента. Вынесено из
/// SmartElementFinder.swift ради лимита файла (600 строк).
extension SmartElementFinder {

    /// Score an element against a natural language description
    /// - Input: элемент и описание в нижнем регистре.
    /// - Output: оценка совпадения от 0 до 1.
    /// - What: складывает вклады ключевых слов типа, текста, aria-label и классов.
    /// - Dependencies: нет.
    static func scoreElement(_ element: ElementInfo, against description: String) -> Float {
        var score: Float = 0

        // Direct type match
        let typeKeywords: [ElementType: [String]] = [
            .sendButton: ["send", "submit", "отправить", "отправка"],
            .input: ["input", "type", "write", "compose", "message", "ввод", "написать"],
            .modelDropdown: ["model", "select", "choose", "модель", "выбор"],
            .newChat: ["new", "create", "start", "новый", "создать", "начать"],
            .effortToggle: ["effort", "thinking", "reasoning", "размышление"],
            .stopButton: ["stop", "cancel", "остановить", "отмена"],
            .loginButton: ["login", "sign in", "войти"],
            .logoutButton: ["logout", "sign out", "выйти"],
            .profileButton: ["profile", "account", "профиль", "аккаунт"],
            .searchButton: ["search", "find", "поиск"],
            .menuButton: ["menu", "menu", "меню"],
            .settingsButton: ["settings", "config", "настройки"],
            .shareButton: ["share", "поделиться"],
            .copyButton: ["copy", "копировать"],
            .deleteButton: ["delete", "remove", "удалить"],
            .refreshButton: ["refresh", "reload", "обновить"]
        ]

        if let keywords = typeKeywords[element.elementType] {
            for keyword in keywords {
                if description.contains(keyword) {
                    score += 0.6
                    break
                }
            }
        }

        // Text match
        if !element.text.isEmpty && description.contains(element.text.lowercased()) {
            score += 0.3
        }

        // Aria-label match
        if !element.ariaLabel.isEmpty && description.contains(element.ariaLabel.lowercased()) {
            score += 0.3
        }

        // Class keyword match
        for type in ElementType.allCases where type != .unknown {
            for keyword in type.classKeywords {
                if description.contains(keyword) && element.classes.contains(where: { $0.lowercased().contains(keyword) }) {
                    score += 0.2
                }
            }
        }

        return min(score, 1.0)
    }

    /// Compute classification confidence score
    /// - Input: тип элемента и его тег, классы, aria-label, текст и иконка.
    /// - Output: уверенность классификации от 0 до 1; для `.unknown` — 0.
    /// - What: базовые 0,3 плюс бонусы за ожидаемый тег, ключевые слова и иконку.
    /// - Dependencies: `ElementType.classKeywords`, `ariaKeywords`, `svgIconNames`.
    static func computeConfidence(
        elementType: ElementType,
        tagName: String,
        classes: [String],
        ariaLabel: String,
        text: String,
        svgName: String
    ) -> Float {
        guard elementType != .unknown else { return 0 }

        var confidence: Float = 0.3 // Base confidence for classified elements

        // Tag match bonus
        let expectedTags: [ElementType: [String]] = [
            .sendButton: ["button", "div", "span"],
            .input: ["input", "textarea", "div"],
            .modelDropdown: ["button", "div", "span", "select"],
            .newChat: ["button", "a", "div"],
            .stopButton: ["button", "div"],
            .loginButton: ["button", "a"],
            .logoutButton: ["button", "a"]
        ]

        if let expected = expectedTags[elementType], expected.contains(tagName) {
            confidence += 0.2
        }

        // Class keyword match bonus
        let classStr = classes.joined(separator: " ").lowercased()
        for keyword in elementType.classKeywords {
            if classStr.contains(keyword) {
                confidence += 0.2
                break
            }
        }

        // Aria-label match bonus
        let ariaLower = ariaLabel.lowercased()
        for keyword in elementType.ariaKeywords {
            if ariaLower.contains(keyword) {
                confidence += 0.2
                break
            }
        }

        // SVG icon match bonus
        if !svgName.isEmpty {
            for icon in elementType.svgIconNames {
                if svgName.lowercased().contains(icon.lowercased()) {
                    confidence += 0.1
                    break
                }
            }
        }

        // Text content match bonus (for buttons)
        if !text.isEmpty && elementType == .sendButton {
            let sendTexts = ["send", "submit", "отправить", "→", "↑"]
            if sendTexts.contains(where: { text.lowercased().contains($0) }) {
                confidence += 0.1
            }
        }

        return min(confidence, 1.0)
    }

    /// Score classification for a specific element type
    /// - Input: проверяемый тип и признаки элемента (в нижнем регистре, где нужно).
    /// - Output: оценка того, что элемент этого типа; 0 — не похож.
    /// - What: правила признаков отдельно для каждого типа.
    /// - Dependencies: `ElementType.classKeywords`, `ariaKeywords`, `svgIconNames`.
    static func scoreClassification(
        type: ElementType,
        tagName: String,
        classesStr: String,
        ariaLabelLower: String,
        textLower: String,
        role: String,
        ariaHasPopup: String,
        inputType: String,
        placeholder: String,
        contentEditable: String,
        svgName: String,
        dataTestIdLower: String,
        position: ElementPosition?
    ) -> Float {
        var score: Float = 0

        // CSS class keywords
        for keyword in type.classKeywords {
            if classesStr.contains(keyword) {
                score += 0.3
                break
            }
        }

        // Aria-label keywords
        for keyword in type.ariaKeywords {
            if ariaLabelLower.contains(keyword) {
                score += 0.3
                break
            }
        }

        // SVG icon names
        for icon in type.svgIconNames {
            if svgName.lowercased().contains(icon.lowercased()) {
                score += 0.2
                break
            }
        }

        // Data-testid
        for keyword in type.classKeywords {
            if dataTestIdLower.contains(keyword) {
                score += 0.2
                break
            }
        }

        // Type-specific heuristics
        switch type {
        case .sendButton:
            // Send button is usually in bottom-right corner
            if let pos = position, pos.y > 400 {
                score += 0.1
            }
            // Usually small and square
            if let pos = position, pos.width > 20 && pos.width < 80 && pos.height > 20 && pos.height < 80 {
                score += 0.1
            }
            // Often has paper plane SVG
            if svgName.lowercased().contains("send") || svgName.lowercased().contains("plane") {
                score += 0.2
            }
            // Text content
            if textLower == "send" || textLower == "отправить" || textLower == "→" || textLower == "↑" {
                score += 0.2
            }
            // Negative: NOT a send button if class contains upgrade/membership/premium/pay
            let negativeKeywords = ["upgrade", "membership", "premium", "pay", "subscription", "billing", "plan", "pro", "enterprise"]
            for keyword in negativeKeywords {
                if classesStr.contains(keyword) {
                    score -= 0.5
                    break
                }
            }

        case .input:
            // Input elements
            if tagName == "input" || tagName == "textarea" {
                score += 0.2
            }
            if contentEditable == "true" {
                score += 0.2
            }
            if !placeholder.isEmpty {
                score += 0.1
            }
            if role == "textbox" {
                score += 0.2
            }

        case .modelDropdown:
            // Dropdown triggers
            if ariaHasPopup == "listbox" || ariaHasPopup == "menu" {
                score += 0.2
            }
            if role == "combobox" {
                score += 0.2
            }
            // Text often contains model name
            if textLower.contains("model") || textLower.contains("gpt") || textLower.contains("claude") {
                score += 0.1
            }

        case .newChat:
            // New chat button
            if svgName.lowercased().contains("plus") || svgName.lowercased().contains("add") {
                score += 0.2
            }
            if textLower.contains("new") || textLower.contains("новый") {
                score += 0.2
            }

        case .effortToggle:
            // Effort toggle
            if textLower.contains("effort") || textLower.contains("thinking") {
                score += 0.2
            }
            if classesStr.contains("effort") || classesStr.contains("thinking") {
                score += 0.2
            }

        case .stopButton:
            // Stop button
            if svgName.lowercased().contains("stop") || svgName.lowercased().contains("square") {
                score += 0.2
            }
            if textLower == "stop" || textLower == "остановить" {
                score += 0.2
            }

        default:
            break
        }

        return score
    }
}
