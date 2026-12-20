import Foundation

extension CEOModeController {
    // MARK: - Fresh answer detection

    /// Что было в чате до отправки: ответ должен быть новее.
    package struct AnswerBaseline {
        package let ids: Set<String>
        package let count: Int

        package init(ids: Set<String>, count: Int) {
            self.ids = ids
            self.count = count
        }

        package init(_ messages: [Message]) {
            self.init(ids: Set(messages.map(\.id)), count: messages.count)
        }
    }

    /// Последнее завершённое сообщение ассистента, появившееся после отправки.
    /// - Input: `messages` — [Message], `baseline` — AnswerBaseline
    /// - Output: String?
    /// - What: Последнее завершённое сообщение ассистента, появившееся после отправки.
    /// - Dependencies: `Message`, `AnswerBaseline`
    package static func freshAssistantAnswer(in messages: [Message], after baseline: AnswerBaseline) -> String? {
        guard messages.count > baseline.count,
              let last = messages.last,
              !baseline.ids.contains(last.id),
              last.role == .assistant, last.isFinished,
              !last.content.isEmpty else { return nil }
        return last.content
    }

    /// Фиксирует состояние чата, отправляет и ждёт ответ именно на это сообщение.
    /// - Input: `post` — () -> Void, `load` — () -> [Message], `timeout` — TimeInterval, `pollNanoseconds` — UInt64
    /// - Output: String
    /// - What: Фиксирует состояние чата, отправляет и ждёт ответ именно на это сообщение.
    /// - Dependencies: `Message`, `TimeInterval`, `UInt64`, `AnswerBaseline`, `AppActionError.failed`, `CEO`
    package static func awaitFreshAnswer(post: () -> Void, load: () -> [Message],
                                 timeout: TimeInterval, pollNanoseconds: UInt64) async throws -> String {
        let baseline = AnswerBaseline(load())
        post()
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            try? await Task.sleep(nanoseconds: pollNanoseconds)
            if let answer = freshAssistantAnswer(in: load(), after: baseline) {
                return answer
            }
        } while Date() < deadline
        throw AppActionError.failed("CEO chat did not answer in time")
    }

    /// Проект задачи среди открытых в приложении (сравнение нормализованных путей).
    /// - Input: `path` — String, `workspaces` — [Workspace]
    /// - Output: Workspace?
    /// - What: Проект задачи среди открытых в приложении (сравнение нормализованных путей).
    /// - Dependencies: `Workspace`, `ChatSession.normalizedPath`
    package static func workspace(matching path: String, in workspaces: [Workspace]) -> Workspace? {
        guard !path.isEmpty else { return nil }
        let target = ChatSession.normalizedPath(path)
        return workspaces.first { ChatSession.normalizedPath($0.path) == target }
    }
}
