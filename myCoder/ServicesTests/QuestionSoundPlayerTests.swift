import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Покрытие `QuestionSoundPlayer`: анти-спам-окно 2 секунды. Звук НЕ
/// проигрывается в тестах — плеер инжектируется, а время передаётся явно,
/// поэтому suite не «дзынькает» и не спит 2 секунды.
@Suite("QuestionSoundPlayer — анти-спам 2с", .serialized)
struct QuestionSoundPlayerTests {

    @Test("play: первый вызов в окне — играет, второй подавляется")
    func playAntiSpamWindow() {
        QuestionSoundPlayer.resetForTesting()
        let start = Date()
        var played = 0
        let spy: (String) -> Void = { _ in played += 1 }

        #expect(QuestionSoundPlayer.play(now: start, playSound: spy))
        #expect(!QuestionSoundPlayer.play(
            now: start.addingTimeInterval(1), playSound: spy))
        // Окно истекло — снова играет.
        #expect(QuestionSoundPlayer.play(
            now: start.addingTimeInterval(2.1), playSound: spy))
        #expect(played == 2)
    }

    @Test("play: окно истекло (>2с) — звук играет снова")
    func playAfterWindowExpires() {
        QuestionSoundPlayer.resetForTesting()
        let start = Date()
        var played = 0
        let spy: (String) -> Void = { _ in played += 1 }

        #expect(QuestionSoundPlayer.play(now: start, playSound: spy))
        #expect(!QuestionSoundPlayer.play(
            now: start.addingTimeInterval(1.9), playSound: spy))
        #expect(QuestionSoundPlayer.play(
            now: start.addingTimeInterval(2.0), playSound: spy))
        #expect(played == 2)
    }
}
