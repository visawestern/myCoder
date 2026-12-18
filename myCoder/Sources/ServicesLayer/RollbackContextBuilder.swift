import Foundation

import MyCoderCore
import MyCoderStorage
/// Сборка контекста отката из реальных сообщений чата: плоские рефы для
/// планирования, список необратимых действий (инструменты, изменившие
/// состояние вне файлов) и текст последнего запроса. Чистая функция —
/// без побочных эффектов, покрыта тестами.
package enum RollbackContextBuilder {

    /// Инструменты, которые считаются необратимыми при откате: их эффект
    /// нельзя отменить восстановлением файлов из снапшотов.
    package static let irreversibleToolNames: Set<String> = [
        "run_command", "git_push", "git_pull", "git_checkout", "git_branch"
    ]

    package struct Input: Equatable {
        package let messages: [RollbackMessageRef]
        package let irreversibleActions: [IrreversibleAgentAction]
        package let lastUserText: String?

        package init(messages: [RollbackMessageRef], irreversibleActions: [IrreversibleAgentAction], lastUserText: String? = nil) {
            self.messages = messages
            self.irreversibleActions = irreversibleActions
            self.lastUserText = lastUserText
        }
    }

    /// - Input: `messages` — история чата.
    /// - Output: ссылки на сообщения, необратимые действия и последний текст пользователя.
    /// - What: обходит историю и собирает данные для плана отката.
    /// - Dependencies: `RollbackMessageRef`, `IrreversibleAgentAction`, `Input`.
    package static func build(from messages: [Message]) -> Input {
        var refs: [RollbackMessageRef] = []
        var actions: [IrreversibleAgentAction] = []
        var lastUserText: String?

        for message in messages {
            refs.append(RollbackMessageRef(
                id: message.id,
                createdAt: message.timestamp.timeIntervalSince1970,
                role: roleName(message.role),
                content: message.content
            ))
            if message.role == .user {
                lastUserText = message.content
            }
            for part in message.parts {
                if case .toolCall(let name, _, _, _) = part,
                   irreversibleToolNames.contains(name) {
                    actions.append(IrreversibleAgentAction(messageID: message.id, toolName: name))
                }
            }
        }
        return Input(messages: refs, irreversibleActions: actions, lastUserText: lastUserText)
    }

    /// - Input: `role` — роль сообщения.
    /// - Output: `user`, `assistant` или `system`.
    /// - What: строковое имя роли.
    /// - Dependencies: `MessageRole`.
    private static func roleName(_ role: MessageRole) -> String {
        switch role {
        case .user: return "user"
        case .assistant: return "assistant"
        case .system: return "system"
        }
    }
}
