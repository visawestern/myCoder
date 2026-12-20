import Foundation

import MyCoderCore
import MyCoderStorage
/// Применение результата отката к чату: урезание видимой части диалога
/// ровно до точки, где откат возможен (с архивацией удаляемого в корзину —
/// ничего не удаляется насовсем), возврат промпта в поле ввода при полном
/// откате последнего запроса, добавление оранжевого чипа отката.
package enum RollbackChatApplier {

    package struct Dependencies {
        package let messages: [Message]
        package let sessionID: String
        package let homeDirectory: URL
        package let removeMessage: (String) throws -> Void
        package let appendMessage: (Message) -> Void
        package let restorePrompt: (String) -> Void

        package init(messages: [Message], sessionID: String, homeDirectory: URL, removeMessage: @escaping (String) throws -> Void, appendMessage: @escaping (Message) -> Void, restorePrompt: @escaping (String) -> Void) {
            self.messages = messages
            self.sessionID = sessionID
            self.homeDirectory = homeDirectory
            self.removeMessage = removeMessage
            self.appendMessage = appendMessage
            self.restorePrompt = restorePrompt
        }
    }

    /// - Input: `chip` — данные отката; `dependencies`; `fileManager`.
    /// - Output: нет; бросает ошибку, если откат невозможен.
    /// - What: строит план, удаляет сообщения и применяет изменения к чату и базе.
    /// - Dependencies: `RollbackChipData`, `Dependencies`, `removedMessages(plan:messages:)`.
    package static func apply(chip: RollbackChipData,
                      dependencies: Dependencies,
                      fileManager: FileManager = .default) throws {
        let plan = chip.report.plan
        var removed = removedMessages(plan: plan, messages: dependencies.messages)

        // При полном откате последнего запроса сам запрос исчезает из чата:
        // его текст возвращается в поле ввода.
        var promptToRestore: String?
        if let prompt = plan.promptRestore,
           let target = dependencies.messages.first(where: { $0.id == plan.targetMessageID }),
           !removed.contains(where: { $0.id == target.id }) {
            removed.append(target)
            promptToRestore = prompt
        }

        if !removed.isEmpty {
            _ = try RollbackChatArchive.archive(
                messages: removed,
                sessionID: dependencies.sessionID,
                homeDirectory: dependencies.homeDirectory
            )
            for message in removed.reversed() {
                try dependencies.removeMessage(message.id)
            }
        }

        if let promptToRestore { dependencies.restorePrompt(promptToRestore) }
        if let content = RollbackChipCodec.encode(chip) {
            dependencies.appendMessage(Message(role: .system, content: content, isFinished: true))
        }
    }

    /// Сообщения, подлежащие удалению: всё, что идёт ПОСЛЕ границы
    /// видимости (`visibilityCutMessageID`).
    /// - Input: `plan` — RollbackPlan, `messages` — [Message]
    /// - Output: [Message]
    /// - What: Сообщения, подлежащие удалению: всё, что идёт ПОСЛЕ границы видимости (`visibilityCutMessageID`).
    /// - Dependencies: `RollbackPlan`, `Message`
    private static func removedMessages(plan: RollbackPlan,
                                        messages: [Message]) -> [Message] {
        guard let cutID = plan.visibilityCutMessageID,
              let cutIndex = messages.firstIndex(where: { $0.id == cutID }) else {
            return []
        }
        return Array(messages.dropFirst(cutIndex + 1))
    }
}
