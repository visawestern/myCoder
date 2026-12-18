import Foundation

/// Один пункт плана в проверке доказательств выполнения (книга, п. 1.5).
package struct PlanEvidenceItem: Equatable, Sendable {
    package let id: String
    package let title: String
    package let status: String

    package init(id: String, title: String, status: String) {
        self.id = id
        self.title = title
        self.status = status
    }
}

/// Почему переход в completed не принят.
package struct PlanCompletionRejection: Equatable, Sendable {
    package let id: String
    package let title: String
    package let reason: String

    package init(id: String, title: String, reason: String) {
        self.id = id
        self.title = title
        self.reason = reason
    }
}

/// Итог проверки: принятые пункты (возможно пониженные) и отклонения.
package struct PlanCompletionDecision: Equatable, Sendable {
    package let accepted: [PlanEvidenceItem]
    package let rejections: [PlanCompletionRejection]

    package init(accepted: [PlanEvidenceItem], rejections: [PlanCompletionRejection]) {
        self.accepted = accepted
        self.rejections = rejections
    }
}

/// Хост не верит чеклисту на слово (книга, п. 1.5): пункт становится
/// completed, только если с момента перевода в in_progress по нему был
/// релевантный вызов инструмента (чтение/запись/поиск/тест). Иначе статус
/// возвращается в in_progress, а модель получает объяснение, что именно нужно
/// сделать. Пункт «Browser verification» дополнительно требует
/// `browser_fetch` со скриншотом.
package enum PlanCompletionEvidenceLogic {

    /// - Input: заголовок пункта.
    /// - Output: true, если это пункт браузерной проверки.
    /// - What: ищет одновременно «browser/браузер» и «verif/провер».
    /// - Dependencies: нет.
    package static func requiresBrowserScreenshot(title: String) -> Bool {
        let lower = title.lowercased()
        let browser = lower.contains("browser") || lower.contains("браузер")
        let verify = lower.contains("verif") || lower.contains("провер")
        return browser && verify
    }

    /// - Input: прежние пункты, предложенные, id с доказанной работой,
    ///   id с браузерным скриншотом.
    /// - Output: принятый список (в порядке предложенного) и отклонения.
    /// - What: completed без доказательств (или browser-пункт без скриншота)
    ///   понижается до in_progress; уже завершённые пункты не перепроверяются.
    /// - Dependencies: `requiresBrowserScreenshot`.
    package static func decide(previous: [PlanEvidenceItem],
                               proposed: [PlanEvidenceItem],
                               evidencedIDs: Set<String>,
                               browserScreenshotIDs: Set<String> = []) -> PlanCompletionDecision {
        let prior = Dictionary(grouping: previous, by: \.id)
        var accepted: [PlanEvidenceItem] = []
        var rejections: [PlanCompletionRejection] = []
        for item in proposed {
            guard item.status == "completed" else {
                accepted.append(item)
                continue
            }
            let before = prior[item.id]?.count == 1 ? prior[item.id]?.first : nil
            if before == item {
                accepted.append(item)
                continue
            }
            if requiresBrowserScreenshot(title: item.title), !browserScreenshotIDs.contains(item.id) {
                accepted.append(PlanEvidenceItem(id: item.id, title: item.title, status: "in_progress"))
                rejections.append(PlanCompletionRejection(
                    id: item.id, title: item.title,
                    reason: "browser verification needs a browser_fetch with a screenshot"))
                continue
            }
            if before?.status != "in_progress" || before?.title != item.title || !evidencedIDs.contains(item.id) {
                accepted.append(PlanEvidenceItem(id: item.id, title: item.title, status: "in_progress"))
                rejections.append(PlanCompletionRejection(
                    id: item.id, title: item.title,
                    reason: "no tool work confirmed for this item since it became in_progress"))
                continue
            }
            accepted.append(item)
        }
        return PlanCompletionDecision(accepted: accepted, rejections: rejections)
    }

    /// - Input: отклонённые переходы.
    /// - Output: объяснение для модели (пустая строка без отклонений).
    /// - What: называет пункты и требует реальной работы перед повторной отметкой.
    /// - Dependencies: нет.
    package static func rejectionMessage(_ rejections: [PlanCompletionRejection]) -> String {
        guard !rejections.isEmpty else { return "" }
        let lines = rejections.map { "• \"\($0.title)\": \($0.reason)" }.joined(separator: "\n")
        return "NOT completed without evidence (status kept in_progress):\n" + lines
            + "\nKeep the target path or command in the title, perform matching work successfully while in_progress, then complete the same item. If ambiguous, keep only one matching item active."
    }
}
