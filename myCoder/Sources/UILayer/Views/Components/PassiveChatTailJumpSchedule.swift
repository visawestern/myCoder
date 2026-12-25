import SwiftUI
import MyCoderServices

/// Existing visual tail-settle sequence only. The caller owns the jump
/// ticket, current session, scroll authority, latch and native destination.
package enum PassiveChatTailJumpSchedule {
    /// - Input: exact existing scroll reader, current last-ID supplier and caller's guarded callbacks.
    /// - Output: same immediate and delayed visual steps, without changing caller state or routes.
    /// - What: share the original tail materialization and live-pin schedule with isolated native tests.
    /// - Dependencies: ScrollViewProxy, ChatScrollLogic, MainActor; caller owns each existing pin.
    @MainActor
    package static func run(
        proxy: ScrollViewProxy, animated: Bool,
        latestMessageID: @escaping () -> String?,
        canSettle: @escaping () -> Bool,
        finish: @escaping () -> Void,
        pin: @escaping () -> Void,
        retryAdmission: @escaping () -> Void
    ) {
        // Фаза 1 — к ПОСЛЕДНЕЙ СТРОКЕ, а не к сентинелу-якорю: по оценкам
        // LazyVStack сентинел уезжал в пустоту за материализованными
        // строками (пустой экран у самого низа). Последняя строка обязана
        // материализоваться с реальной высотой.
        let scrollToTail = {
            if let lastID = latestMessageID() {
                proxy.scrollTo(lastID, anchor: .bottom)
            } else {
                proxy.scrollTo(ChatScrollLogic.bottomAnchorID, anchor: .bottom)
            }
        }
        if animated {
            withAnimation(.easeOut(duration: 0.2)) { scrollToTail() }
        } else {
            scrollToTail()
        }
        // Фаза 2. Основную работу делает наблюдатель кадра документа (C2):
        // пока latch включён, каждое домеривание хвоста прижимает ленту к
        // низу в том же проходе раскладки. Повторный `scrollTo` к последней
        // строке (S1, 2026-12-13): после первой прокрутки LazyVStack мог
        // разматериализовать хвост, и высота документа осталась из оценок —
        // одно прижатие по offset ставило вьюпорт в пустоту (белый экран).
        // Повторный id-scrollTo заставляет стек материализовать строку с
        // реальной высотой; прижатие после него клампит возможный перелёт.
        // S1c: пин — отдельным тиком ПОСЛЕ того, как scrollTo применился:
        // немедленный pin в том же тике scrollTo перекрывал вновь, и offset
        // оставался на reading-позиции ниже max, а её settle-уменьшение
        // гасило latch (кнопка возвращалась при видимом хвосте).
        for delay in [0.12, 0.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard canSettle() else {
                    if delay == 0.5 { finish() }
                    return
                }
                scrollToTail()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    defer {
                        if delay == 0.5 {
                            finish()
                            retryAdmission()
                        }
                    }
                    guard canSettle() else { return }
                    pin()
                }
            }
        }
    }
}
