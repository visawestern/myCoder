import Foundation

import MyCoderCore

/// Показ решений пользователю (книга, п. 3.1): вью показывает карточки и
/// вопросы и возвращает вердикт; исполнения инструментов в вью нет.
@MainActor
package protocol TurnApprovalPresenter {
    /// - Input: карточки одобрения и id сообщения хода.
    /// - Output: нет.
    /// - What: регистрирует карточки в чате (уведомление, звук).
    /// - Dependencies: нет.
    func presentApprovals(_ approvals: [PendingToolApproval], assistantID: String)

    /// - Input: карточка и id сообщения.
    /// - Output: true — пользователь разрешил.
    /// - What: ждёт вердикт пользователя по показанной карточке.
    /// - Dependencies: нет.
    func awaitVerdict(_ approval: PendingToolApproval, assistantID: String) async -> Bool

    /// - Input: вопрос модели пользователю или nil (скрыть).
    /// - Output: нет.
    /// - What: показывает интерактивный вопрос над полем ввода.
    /// - Dependencies: нет.
    func presentQuestion(_ pending: PendingQuestionRequest?)
    /// - Input: exact captured question with request and session IDs.
    /// - Output: true only for the presenter of the same owner and card.
    /// - What: never implicitly use an unscoped legacy presentation.
    /// - Dependencies: actual presenter ownership check.
    func presentCapturedQuestion(_ pending: PendingQuestionRequest) -> Bool

    /// - Input: exact retired request ID of this captured question.
    /// - Output: none.
    /// - What: dismiss only that request, never a new owner's card.
    /// - Dependencies: actual presenter request identity.
    func dismissCapturedQuestion(requestID: String)
}

extension TurnApprovalPresenter {
    /// - Input: exact captured request.
    /// - Output: false until the presenter supports the ownership contract.
    /// - What: no implicit legacy fallback or question creation.
    /// - Dependencies: none.
    package func presentCapturedQuestion(_ pending: PendingQuestionRequest) -> Bool { false }

    /// - Input: exact retired request ID.
    /// - Output: none.
    /// - What: no generic nil dismissal for a presenter without exact ownership support.
    /// - Dependencies: none.
    package func dismissCapturedQuestion(requestID: String) {}
}
