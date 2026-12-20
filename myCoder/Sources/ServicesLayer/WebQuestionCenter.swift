import Foundation
import Synchronization

import MyCoderCore
import MyCoderStorage
/// Одноместный почтовый ящик интерактивного вопроса. Драйвер агента
/// регистрирует вопрос (`register`), UI показывает карточку
/// (`PlanQuestionCardView`), пользователь отвечает — `resolve` отпускает
/// ожидание драйвера. Ожидание реализовано continuation'ами и не блокирует
/// cooperative thread или MainActor.
/// Один ящик на `AppEnvironment` (книга, п. 3.4), в `ToolRuntimeServices`.
package final class WebQuestionCenter: Sendable {

    private struct Waiter: Sendable {
        package let requestID: String
        package let token: UUID
        package let continuation: CheckedContinuation<[[String]]?, Never>
        package var timeoutTask: Task<Void, Never>?
    }

    /// Всё состояние почтового ящика под одним `Mutex` (книга, п. 4.2).
    private struct State: Sendable {
        var pending: PendingQuestionRequest?
        var answers: [[String]]?
        var answeredID: String?
        var waiter: Waiter?
    }

    private let state = Mutex(State())

    /// - Input: waiter и ответ (nil — разбудить без ответа).
    /// - Output: нет.
    /// - What: отменяет таймаут и отпускает continuation.
    /// - Dependencies: нет.
    private func resume(_ waiter: Waiter?, with answers: [[String]]?) {
        waiter?.timeoutTask?.cancel()
        waiter?.continuation.resume(returning: answers)
    }

    /// Зарегистрировать активный вопрос (перед показом карточки).
    /// Замена вопроса завершает прежнее ожидание с nil, чтобы старый драйвер
    /// не остался заблокированным и не получил ответ на новый вопрос.
    ///
    /// - Input: запрос вопроса.
    /// - Output: нет.
    /// - What: ставит вопрос активным, сбрасывает ответ и отпускает прежнего ждущего.
    /// - Dependencies: `Mutex`, `resume`.
    package func register(_ request: PendingQuestionRequest) {
        let previous = state.withLock { state -> Waiter? in
            let previous = state.waiter
            state.waiter = nil
            state.pending = request
            state.answers = nil
            state.answeredID = nil
            return previous
        }
        resume(previous, with: nil)
    }

    /// Ответ пользователя на активный вопрос. Устаревший id игнорируется.
    ///
    /// - Input: id вопроса и ответы.
    /// - Output: нет.
    /// - What: сохраняет ответ и отпускает ожидающего, если id совпал.
    /// - Dependencies: `Mutex`, `resume`.
    package func resolve(requestID: String, answers: [[String]]) {
        let result = state.withLock { state -> (waiter: Waiter?, answers: [[String]]?)? in
            guard state.pending?.requestID == requestID, state.answers == nil else {
                return nil
            }
            state.answers = answers
            state.answeredID = requestID
            state.pending = nil
            guard state.waiter?.requestID == requestID else { return (nil, nil) }
            let current = state.waiter
            state.waiter = nil
            return (current, answers)
        }
        guard let result else { return }
        resume(result.waiter, with: result.answers)
    }

    /// Текущий активный вопрос (для восстановления UI после перерисовки).
    package var current: PendingQuestionRequest? {
        state.withLock { $0.pending }
    }

    /// Ответ на уже разрешённый вопрос, или nil.
    ///
    /// - Input: id вопроса.
    /// - Output: сохранённые ответы, если вопрос уже разрешён.
    /// - What: читает состояние под `Mutex`.
    /// - Dependencies: `Mutex`.
    package func answer(for requestID: String) -> [[String]]? {
        state.withLock { state in
            guard state.answeredID == requestID else { return nil }
            return state.answers
        }
    }

    /// Ждёт ответ именно на `requestID`, не блокируя поток. Тайм-аут и отмена
    /// возвращают nil; уже сохранённый ответ возвращается немедленно.
    ///
    /// - Input: id вопроса и таймаут в секундах.
    /// - Output: ответы или nil.
    /// - What: под `Mutex` решает, ждать ли; затем вешает continuation,
    ///   ставит таймаут и обрабатывает отмену.
    /// - Dependencies: `Mutex`, `finishWait`.
    package func awaitAnswer(requestID: String, timeoutSeconds: Int = 3600) async -> [[String]]? {
        let token = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let registration = state.withLock {
                    state -> (shouldWait: Bool, answers: [[String]]?, previous: Waiter?) in
                    if state.answeredID == requestID, let answers = state.answers {
                        return (false, answers, nil)
                    }
                    guard timeoutSeconds > 0, state.pending?.requestID == requestID else {
                        return (false, nil, nil)
                    }
                    let previous = state.waiter
                    state.waiter = Waiter(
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
                let stillWaiting = state.withLock { state -> Bool in
                    guard state.waiter?.token == token else { return false }
                    state.waiter?.timeoutTask = timeout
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

    /// - Input: id вопроса и токен ожидания.
    /// - Output: нет.
    /// - What: снимает ожидание (если оно ещё то самое) и отпускает его с nil.
    /// - Dependencies: `Mutex`, `resume`.
    private func finishWait(requestID: String, token: UUID) {
        let current = state.withLock { state -> Waiter? in
            guard state.waiter?.requestID == requestID, state.waiter?.token == token else {
                return nil
            }
            let current = state.waiter
            state.waiter = nil
            return current
        }
        resume(current, with: nil)
    }

    /// Сброс состояния (для тестов). Ожидание завершается, а не остаётся
    /// висеть после очистки почтового ящика.
    ///
    /// - Input: нет.
    /// - Output: нет.
    /// - What: чистит вопрос/ответ/ожидание и будит ожидающего с nil.
    /// - Dependencies: `Mutex`, `resume`.
    package func resetForTesting() {
        let previous = state.withLock { state -> Waiter? in
            let previous = state.waiter
            state.waiter = nil
            state.pending = nil
            state.answers = nil
            state.answeredID = nil
            return previous
        }
        resume(previous, with: nil)
    }
}
