import Foundation

/// Одноместный почтовый ящик интерактивного вопроса. Драйвер агента
/// регистрирует вопрос (`register`), UI показывает карточку
/// (`PlanQuestionCardView`), пользователь отвечает — `resolve` отпускает
/// ожидание драйвера. Паттерн такой же, как у `WebToolApprovalBox`
/// (одно место, потокобезопасно, устаревшие id игнорируются).
final class WebQuestionCenter: @unchecked Sendable {
    static let shared = WebQuestionCenter()

    private let lock = NSLock()
    private let answerSemaphore = DispatchSemaphore(value: 0)
    private var pending: PendingQuestionRequest?
    private var answers: [[String]]?
    private var answeredID: String?

    /// Зарегистрировать активный вопрос (перед показом карточки).
    ///
    /// Вход: запрос с вопросами. Выход: нет.
    /// Зависимости: нет.
    func register(_ request: PendingQuestionRequest) {
        lock.lock()
        pending = request
        answers = nil
        answeredID = nil
        lock.unlock()
    }

    /// Ответ пользователя на активный вопрос.
    ///
    /// Вход: requestID и массив ответов (по одному на вопрос).
    /// Выход: нет; устаревший id игнорируется.
    /// Зависимости: нет.
    func resolve(requestID: String, answers: [[String]]) {
        lock.lock()
        guard pending?.requestID == requestID, self.answers == nil else {
            lock.unlock()
            return
        }
        self.answers = answers
        self.answeredID = requestID
        pending = nil
        lock.unlock()
        answerSemaphore.signal()
    }

    /// Текущий активный вопрос (для восстановления UI после перерисовки).
    var current: PendingQuestionRequest? {
        lock.lock()
        defer { lock.unlock() }
        return pending
    }

    /// Ответ на уже разрешённый вопрос, или nil.
    func answer(for requestID: String) -> [[String]]? {
        lock.lock()
        defer { lock.unlock() }
        guard answeredID == requestID else { return nil }
        return answers
    }

    /// Ограниченное ожидание ответа пользователя; nil при тайм-ауте.
    ///
    /// Вход: лимит секунд. Выход: массив ответов или nil.
    /// Зависимости: нет.
    func awaitAnswer(timeoutSeconds: Int = 3600) -> [[String]]? {
        let result = answerSemaphore.wait(timeout: .now() + TimeInterval(timeoutSeconds))
        if result == .timedOut { return nil }
        lock.lock()
        defer { lock.unlock() }
        return answers
    }

    /// Сброс состояния (для тестов).
    func resetForTesting() {
        lock.lock()
        pending = nil
        answers = nil
        answeredID = nil
        lock.unlock()
    }
}