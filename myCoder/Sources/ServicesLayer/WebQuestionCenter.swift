import Foundation

import MyCoderCore
import MyCoderStorage
/// Одноместный почтовый ящик интерактивного вопроса. Драйвер агента
/// регистрирует вопрос (`register`), UI показывает карточку
/// (`PlanQuestionCardView`), пользователь отвечает — `resolve` отпускает
/// ожидание драйвера. Ожидание реализовано continuation'ами и не блокирует
/// cooperative thread или MainActor.
package final class WebQuestionCenter: @unchecked Sendable {
    package static let shared = WebQuestionCenter()

    private struct Waiter {
        package let requestID: String
        package let token: UUID
        package let continuation: CheckedContinuation<[[String]]?, Never>
        package var timeoutTask: Task<Void, Never>?
    }

    private let lock = NSLock()
    private var pending: PendingQuestionRequest?
    private var answers: [[String]]?
    private var answeredID: String?
    private var waiter: Waiter?

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func resume(_ waiter: Waiter?, with answers: [[String]]?) {
        waiter?.timeoutTask?.cancel()
        waiter?.continuation.resume(returning: answers)
    }

    /// Зарегистрировать активный вопрос (перед показом карточки).
    /// Замена вопроса завершает прежнее ожидание с nil, чтобы старый драйвер
    /// не остался заблокированным и не получил ответ на новый вопрос.
    package func register(_ request: PendingQuestionRequest) {
        let previous = locked { () -> Waiter? in
            let previous = waiter
            waiter = nil
            pending = request
            answers = nil
            answeredID = nil
            return previous
        }
        resume(previous, with: nil)
    }

    /// Ответ пользователя на активный вопрос. Устаревший id игнорируется.
    package func resolve(requestID: String, answers: [[String]]) {
        let result = locked { () -> (waiter: Waiter?, answers: [[String]]?)? in
            guard pending?.requestID == requestID, self.answers == nil else {
                return nil
            }
            self.answers = answers
            answeredID = requestID
            pending = nil
            guard waiter?.requestID == requestID else { return (nil, nil) }
            let current = waiter
            waiter = nil
            return (current, answers)
        }
        guard let result else { return }
        resume(result.waiter, with: result.answers)
    }

    /// Текущий активный вопрос (для восстановления UI после перерисовки).
    package var current: PendingQuestionRequest? {
        locked { pending }
    }

    /// Ответ на уже разрешённый вопрос, или nil.
    package func answer(for requestID: String) -> [[String]]? {
        locked {
            guard answeredID == requestID else { return nil }
            return answers
        }
    }

    /// Ждёт ответ именно на `requestID`, не блокируя поток. Тайм-аут и отмена
    /// возвращают nil; уже сохранённый ответ возвращается немедленно.
    package func awaitAnswer(requestID: String, timeoutSeconds: Int = 3600) async -> [[String]]? {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let registration = locked { () -> (shouldWait: Bool, answers: [[String]]?, previous: Waiter?) in
                    if answeredID == requestID, let answers {
                        return (false, answers, nil)
                    }
                    guard timeoutSeconds > 0, pending?.requestID == requestID else {
                        return (false, nil, nil)
                    }
                    let previous = waiter
                    waiter = Waiter(
                        requestID: requestID,
                        token: token,
                        continuation: continuation
                    )
                    return (true, nil, previous)
                }
                guard registration.shouldWait else {
                    continuation.resume(returning: registration.answers)
                    return
                }
                resume(registration.previous, with: nil)

                let timeout = Task { [weak self] in
                    do {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds) * 1_000_000_000)
                    } catch {
                        return
                    }
                    self?.finishWait(requestID: requestID, token: token)
                }
                let stillWaiting = locked { () -> Bool in
                    guard waiter?.token == token else { return false }
                    waiter?.timeoutTask = timeout
                    return true
                }
                if stillWaiting {
                    if Task.isCancelled {
                        finishWait(requestID: requestID, token: token)
                    }
                } else {
                    timeout.cancel()
                }
            }
        } onCancel: {
            finishWait(requestID: requestID, token: token)
        }
    }

    private func finishWait(requestID: String, token: UUID) {
        let current = locked { () -> Waiter? in
            guard waiter?.requestID == requestID, waiter?.token == token else {
                return nil
            }
            let current = waiter
            waiter = nil
            return current
        }
        resume(current, with: nil)
    }

    /// Сброс состояния (для тестов). Ожидание завершается, а не остаётся
    /// висеть после очистки почтового ящика.
    package func resetForTesting() {
        let previous = locked { () -> Waiter? in
            let previous = waiter
            waiter = nil
            pending = nil
            answers = nil
            answeredID = nil
            return previous
        }
        resume(previous, with: nil)
    }
}
