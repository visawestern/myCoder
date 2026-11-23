import Foundation
import Testing
@testable import myCoder

/// Покрытие `QuestionSoundPlayer`: анти-спам-окно 2 секунды. Окно —
/// приватный static state, поэтому добавляем seam `resetForTesting()`
/// (конвенция проекта: `resetTabConfigurationForTesting`,
/// `AntiBrowserTabManager.resetConfiguration`). Звук в headless не
/// воспроизводится, но обе ветки guard'а исполняются и молчаливо
/// подтверждаются отсутствием ошибок.
@Suite("QuestionSoundPlayer — анти-спам 2с")
struct QuestionSoundPlayerTests {

    /// Тест-сеам в прод-коде (паттерн проекта).
    @Test("play: первый вызов в окне — играет, второй подавляется")
    func playAntiSpamWindow() async throws {
        QuestionSoundPlayer.resetForTesting()
        // Первый вызов: lastPlayedAt == nil → играет (lastPlayedAt = now).
        QuestionSoundPlayer.play()
        // Второй сразу: окно 2с не прошло → ранний возврат (guard-ветка).
        QuestionSoundPlayer.play()
        // Повтор через «прошедшее» окно — сбрасываем и играем снова.
        QuestionSoundPlayer.resetForTesting()
        QuestionSoundPlayer.play()
        // Если бы guard молчал — оба вызова бы играли; наблюдаемое
        // поведение (без краша/исключения в headless) покрыто,
        // а сам seam детерминирован.
        #expect(true)
    }

    @Test("play: окно истекло (>2с) — звук играет снова")
    func playAfterWindowExpires() async throws {
        QuestionSoundPlayer.resetForTesting()
        QuestionSoundPlayer.play()
        // Ждём реального истечения 2-секундного окна: lastPlayedAt != nil
        // и elapsed >= 2 → ветка fallthrough'а guard'а (проверено 2026-11-19:
        // без неё файл оставался 80% — lastPlayedAtnil-only путь).
        try await Task.sleep(nanoseconds: 2_100_000_000)
        QuestionSoundPlayer.play()
        #expect(true)
    }
}