import Foundation

import MyCoderCore
import MyCoderStorage
/// Решения цикла инструментов прямого OpenAI-совместимого хода
/// (`ChatPanelView+DirectOpenAI`), вынесенные из вьюхи, чтобы их можно было
/// проверить тестами.
///
/// Разбор живого случая 2026-12-12 (аквариум, локальная Qwen): ход молча
/// закончился на лимите 15 итераций. Проверка лимита внутри цикла была
/// недостижима (`iteration >= maxIterations` при `0..<maxIterations`), и
/// ответом становилась проза последнего шага — тот же текст второй раз и
/// без объяснения, почему модель встала.
package enum DirectTurnLoopLogic {
    /// Предел шагов одного хода — тот же, что у веб-драйвера
    /// (`IdleLoopDetector.hardIterationCap`), а не прежние 15.
    package static let maxIterations = IdleLoopDetector.hardIterationCap

    /// - Input: номер итерации (с нуля) и предел.
    /// - Output: true на последней итерации цикла.
    /// - What: на последнем шаге вызовы уже не исполняются — их показывают
    ///   спойлером «не исполнено: лимит», а ход закрывается пояснением.
    /// - Dependencies: нет.
    package static func isLastIteration(_ iteration: Int, maxIterations: Int = maxIterations) -> Bool {
        iteration >= maxIterations - 1
    }

    /// - Input: ответ без вызовов, был ли уже толчок в этом ходе, была ли
    ///   подсказка о битом блоке, номер итерации и предел.
    /// - Output: true, если модели нужно один раз напомнить выполнить
    ///   объявленное действие вызовом.
    /// - What: то же правило, что у `WebChatDriver`: модель пишет
    ///   «сейчас создам файл», но блока вызова нет — без толчка ход
    ///   заканчивается обещанием вместо результата.
    /// - Dependencies: `DanglingIntentLogic.announcesAction`.
    package static func shouldNudgeDanglingIntent(response: String,
                                          alreadyNudged: Bool,
                                          hadMalformedFeedback: Bool,
                                          iteration: Int,
                                          maxIterations: Int = maxIterations) -> Bool {
        guard !alreadyNudged, !hadMalformedFeedback, iteration + 1 < maxIterations else { return false }
        return DanglingIntentLogic.announcesAction(response)
    }

    /// - Input: исчерпан ли предел, предел шагов.
    /// - Output: итоговый текст ответа: пояснение о лимите или пусто.
    /// - What: при исчерпании проза последнего шага уже стоит в таймлайне,
    ///   поэтому ответом идёт короткое пояснение, а не её повтор.
    /// - Dependencies: `L.t`, `AppLocalizationKey.locTurnStepLimitReached`.
    package static func limitNotice(maxIterations: Int = maxIterations) -> String {
        L.t(AppLocalizationKey.locTurnStepLimitReached, "\(maxIterations)")
    }
}
