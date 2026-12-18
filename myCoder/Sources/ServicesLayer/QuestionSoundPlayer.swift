import AppKit

import MyCoderCore
import MyCoderStorage
/// Короткий мультяшный звук «вопрошания» для интерактивных вопросов
/// (`ask_user`) и подтверждений запуска тулов. Анти-спам: минимум 2 секунды
/// между проигрываниями.
package enum QuestionSoundPlayer {
    private static var lastPlayedAt: Date?

    /// Проиграть звук (если прошло достаточно времени с прошлого раза).
    ///
    /// Вход: текущее время и проигрыватель звука (инъекция — тесты не должны
    /// издавать звуки). Выход: `true`, если звук действительно проигран.
    /// Зависимости: по умолчанию `NSSound`.
    @discardableResult
    /// - Input: `now` — Date, `playSound` — (String) -> Void
    /// - Output: Bool
    /// - What: Проиграть звук (если прошло достаточно времени с прошлого раза).
    /// - Dependencies: `NSSound`, `Pop`
    package static func play(
        now: Date = Date(),
        playSound: (String) -> Void = { name in
            // Tink — короткий высокий «мультяшный» сигнал вопрошания; Pop —
            // запасной.
            let sound = NSSound(named: name) ?? NSSound(named: "Pop")
            sound?.play()
        }
    ) -> Bool {
        if let last = lastPlayedAt, now.timeIntervalSince(last) < 2 { return false }
        lastPlayedAt = now
        playSound("Tink")
        return true
    }

    /// Тест-сеам (конвенция проекта — как `resetTabConfigurationForTesting`):
    /// сбрасывает анти-спам-окно, чтобы тесты не зависели от порядка
    /// вызовов в общем процессе (окно — static state).
    /// - Input: нет
    /// - Output: нет
    /// - What: Тест-сеам (конвенция проекта — как `resetTabConfigurationForTesting`): сбрасывает анти-спам-окно, чтобы тесты не зависели от порядка вызовов в общем процессе (окно — static state).
    /// - Dependencies: нет
    package static func resetForTesting() {
        lastPlayedAt = nil
    }
}
