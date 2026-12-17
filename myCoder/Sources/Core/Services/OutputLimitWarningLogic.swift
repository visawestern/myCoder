import Foundation

/// Предупреждение после повторных обрывов ответа лимитом вывода (п. 1.1).
package enum OutputLimitWarningLogic {

    /// - Input: причина финиша последнего ответа, счётчик прошлых обрывов и
    ///   число авто-продолжений в этом ответе.
    /// - Output: новый счётчик подряд идущих обрывов (0 после нормального
    ///   ответа). Один обрыв с исчерпанными продолжениями уже считается
    ///   повторным (первичный обрыв + продолжения), поэтому карточка
    ///   показывается после N продолжений без ожидания следующего хода.
    /// - What: обрыв лимитом копит счётчик, любой другой финиш его сбрасывает.
    /// - Dependencies: `StreamContinuationLogic.isCutByOutputLimit`.
    package static func nextCount(finishReason: String?, previous: Int, continuationsUsed: Int = 0) -> Int {
        guard StreamContinuationLogic.isCutByOutputLimit(finishReason: finishReason) else {
            return 0
        }
        return max(0, previous) + 1 + max(0, continuationsUsed)
    }

    /// - Input: счётчик обрывов подряд.
    /// - Output: true — пора показать карточку «поднять лимит?».
    /// - What: порог карточки — два обрыва подряд.
    /// - Dependencies: нет.
    package static func shouldShowCard(count: Int) -> Bool {
        count >= 2
    }

    /// - Input: сколько токенов было в оборванном ответе (если известно).
    /// - Output: текст карточки на языке интерфейса.
    /// - What: с известным лимитом называет число токенов, иначе говорит общее.
    /// - Dependencies: `L.t`.
    package static func cardMessage(limit: Int? = nil) -> String {
        if let limit, limit > 0 {
            return L.t("The provider keeps cutting replies at %@ output tokens. Raise the max tokens limit for this model?",
                       String(limit))
        }
        return L.t("The provider keeps cutting replies at its output limit. Raise the max tokens limit for this model?")
    }
}
