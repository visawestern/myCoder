import SwiftUI

extension MessageRow: Equatable {
    /// Отпечаток входа строки для `.equatable()`: стрим-чанк одного
    /// сообщения не перерисовывает остальные строки чата (owner report
    /// 2026-12-06), а изменившаяся строка перерисовывается только сама.
    ///
    /// - Input: `lhs`, `rhs` — строки с входами.
    /// - Output: равны ли все входы, влияющие на рендер.
    /// - What: сравнивает id/корень/сессию/пару/подсветку и отпечаток
    ///   сообщения (`RenderedPairBuilder.contentHash` плюс поля, которых
    ///   хэш не покрывает: мета результатов, вложения, одобрения, сводка).
    /// - Dependencies: `RenderedPairBuilder.contentHash`.
    static func == (lhs: MessageRow, rhs: MessageRow) -> Bool {
        lhs.equalityFingerprint == rhs.equalityFingerprint
    }

    private var equalityFingerprint: Int {
        var hasher = Hasher()
        hasher.combine(message.id)
        // Тема — рендер-значимый вход: без неё .equatable() кэширует строку
        // со старой палитрой после смены темы (серые блоки до перезахода).
        hasher.combine(theme.rawValue)
        hasher.combine(projectRoot)
        hasher.combine(sessionID)
        hasher.combine(pairIndex)
        hasher.combine(isHighlighted)
        hasher.combine(RenderedPairBuilder.contentHash(message: message, projectRoot: projectRoot))
        hasher.combine(message.isFinished)
        hasher.combine(message.reasoningSegments)
        hasher.combine(message.serverID)
        hasher.combine(message.agentName)
        hasher.combine(message.contextSummary)
        hasher.combine(message.tokensAdded)
        hasher.combine(message.tokensRemoved)
        hasher.combine(message.pendingApprovalID)
        hasher.combine(message.pendingApprovalTool)
        hasher.combine(message.pendingApprovalMessage)
        hasher.combine(message.pendingApprovalIsDestructive)
        hasher.combine(message.files?.map(\.path) ?? [])
        for image in message.attachedImages ?? [] {
            hasher.combine(image.id)
            hasher.combine(image.base64)
            hasher.combine(image.mimeType)
        }
        hasher.combine(message.rawResponses ?? [])
        hasher.combine(String(describing: message.sendInfo))
        for approval in message.pendingApprovals {
            hasher.combine(approval.id)
            hasher.combine(approval.callID)
            hasher.combine(approval.tool)
            hasher.combine(approval.message)
            hasher.combine(approval.accessGrant)
            hasher.combine(approval.isDestructive)
        }
        for callID in message.toolResultMeta.keys.sorted() {
            guard let meta = message.toolResultMeta[callID] else { continue }
            hasher.combine(callID)
            hasher.combine(meta.hasStoredResult)
            hasher.combine(meta.length)
        }
        return hasher.finalize()
    }
}


