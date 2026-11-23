import AppKit

/// Короткий мультяшный звук «вопрошания» для интерактивных вопросов
/// (`ask_user`) и подтверждений запуска тулов. Анти-спам: минимум 2 секунды
/// между проигрываниями.
enum QuestionSoundPlayer {
    private static var lastPlayedAt: Date?

    /// Проиграть звук (если прошло достаточно времени с прошлого раза).
    ///
    /// Вход: нет. Выход: нет (side effect: звук).
    /// Зависимости: `NSSound`.
    static func play() {
        let now = Date()
        if let last = lastPlayedAt, now.timeIntervalSince(last) < 2 { return }
        lastPlayedAt = now
        // Tink — короткий высокий «мультяшный» сигнал вопрошания; Pop —
        // запасной.
        let sound = NSSound(named: "Tink") ?? NSSound(named: "Pop")
        sound?.play()
    }

    /// Тест-сеам (конвенция проекта — как `resetTabConfigurationForTesting`):
    /// сбрасывает анти-спам-окно, чтобы тесты не зависели от порядка
    /// вызовов в общем процессе (окно — static state).
    static func resetForTesting() {
        lastPlayedAt = nil
    }
}
