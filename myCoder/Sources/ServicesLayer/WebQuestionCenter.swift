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
        /// Non-nil until the same captured router consumes or retires its question.
        var capturedID: String?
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
            // Legacy replacement behavior is preserved. Retire any old captured
            // lease so its late callback cannot clear this new question.
            state.capturedID = nil
            state.answers = nil
            state.answeredID = nil
            return previous
        }
        resume(previous, with: nil)
    }

    /// - Input: new exact captured question, after the MainActor owner check.
    /// - Output: true only when this router owns the still-unoccupied mailbox.
    /// - What: do not replace another active question or an unconsumed captured answer.
    /// - Dependencies: the same mutex as ordinary register and resolve.
    package func registerCapturedIfFree(_ request: PendingQuestionRequest) -> Bool {
        state.withLock { state in
            guard request.replyOrigin == .capturedLocal,
                  state.pending == nil, state.capturedID == nil, state.waiter == nil else { return false }
            state.pending = request
            state.capturedID = request.requestID
            state.answers = nil
            state.answeredID = nil
            return true
        }
    }

    /// - Input: exact old request ID.
    /// - Output: whether this captured router still owns its mailbox lease.
    /// - What: release only its own question, answer and waiter; a successor remains untouched.
    /// - Dependencies: Mutex, resume.
    package func finishCaptured(requestID: String) -> Bool {
        let result = state.withLock { state -> (owned: Bool, waiter: Waiter?) in
            guard state.capturedID?.utf8.elementsEqual(requestID.utf8) == true else { return (false, nil) }
            state.capturedID = nil
            if state.pending?.requestID.utf8.elementsEqual(requestID.utf8) == true {
                state.pending = nil
            }
            if state.answeredID?.utf8.elementsEqual(requestID.utf8) == true {
                state.answers = nil
                state.answeredID = nil
            }
            let waiter = state.waiter?.requestID.utf8.elementsEqual(requestID.utf8) == true ? state.waiter : nil
            if waiter != nil { state.waiter = nil }
            return (true, waiter)
        }
        resume(result.waiter, with: nil)
        return result.owned
    }

    /// Ответ пользователя на активный вопрос. Устаревший id игнорируется.
    ///
    /// - Input: id вопроса и ответы.
    /// - Output: нет.
    /// - What: сохраняет ответ и отпускает ожидающего, если id совпал.
    /// - Dependencies: `Mutex`, `resume`.
    package func resolve(requestID: String, answers: [[String]]) {
        _ = resolve(requestID: requestID, answers: answers, capturedSessionID: nil)
    }

    /// - Input: the exact typed local card and its submitted answers.
    /// - Output: true only if its own live mailbox received those answers.
    /// - What: authorize the local reply under the mailbox lock, without touching a later request.
    /// - Dependencies: resolve and the exact request/session identity held by the captured lease.
    package func resolveCaptured(_ request: PendingQuestionRequest, answers: [[String]]) -> Bool {
        guard request.replyOrigin == .capturedLocal else { return false }
        return resolve(requestID: request.requestID, answers: answers, capturedSessionID: request.sessionID)
    }

    /// - Input: submitted request and optional exact captured session.
    /// - Output: whether the corresponding pending request accepted the answer.
    /// - What: keep legacy and captured reply paths separate before writing the mailbox.
    /// - Dependencies: current lease, Mutex, resume.
    private func resolve(requestID: String, answers: [[String]], capturedSessionID: String?) -> Bool {
        let result = state.withLock { state -> (waiter: Waiter?, answers: [[String]]?)? in
            guard let pending = state.pending, state.answers == nil else { return nil }
            if let capturedSessionID {
                guard pending.replyOrigin == .capturedLocal,
                      state.capturedID?.utf8.elementsEqual(requestID.utf8) == true,
                      pending.requestID.utf8.elementsEqual(requestID.utf8),
                      pending.sessionID.utf8.elementsEqual(capturedSessionID.utf8) else { return nil }
            } else {
                guard pending.replyOrigin == .existingRoute, pending.requestID == requestID else { return nil }
            }
            state.answers = answers
            state.answeredID = requestID
            state.pending = nil
            guard state.waiter?.requestID == requestID else { return (nil, nil) }
            let current = state.waiter
            state.waiter = nil
            return (current, answers)
        }
        guard let result else { return false }
        resume(result.waiter, with: result.answers)
        return true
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
            state.capturedID = nil
            return previous
        }
        resume(previous, with: nil)
    }
}
