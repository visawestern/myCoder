import AppKit

import MyCoderCore
import MyCoderStorage
import Synchronization


/// Short glass chimes with a soft attack and a fading, slightly detuned overtone.
package enum ChatSound: String, CaseIterable, Sendable {
    case question, approval, completion

    private var notes: [(start: Double, pitch: Double, level: Double)] {
        switch self {
        case .question: return [(0, 659.26, 0.12), (0.115, 880, 0.105)]
        case .approval: return [(0, 523.25, 0.13), (0.165, 523.25, 0.09)]
        case .completion: return [(0, 783.99, 0.105), (0.12, 659.26, 0.09), (0.25, 523.25, 0.115)]
        }
    }

    /// - Input: the cue's own score, in seconds, Hz and peak amplitude.
    /// - Output: mono 16-bit PCM WAV suitable for NSSound.
    /// - What: fade both ends to zero and keep the transient below the fundamental.
    /// - Dependencies: Foundation.Data.
    package func wave() -> Data {
        let rate = 24_000
        let score = notes
        let length = Int(((score.last?.start ?? 0) + 0.62) * Double(rate))
        var samples = [Double](repeating: 0, count: length)
        for note in score {
            let start = Int(note.start * Double(rate))
            for index in start..<length {
                let time = Double(index - start) / Double(rate)
                let phase = time * note.pitch * 2 * Double.pi
                let onset = min(time / 0.016, 1)
                let fade = min(Double(length - 1 - index) / 960, 1)
                let envelope = onset * onset * (3 - 2 * onset) * fade * exp(-6.5 * time)
                let shimmer = 0.18 * sin(phase * 2.006) + 0.055 * sin(phase * 3.014)
                samples[index] += note.level * envelope * (sin(phase) + exp(-9 * time) * shimmer)
            }
        }
        var data = Data()
        /// - Input: a PCM sample or WAV header field.
        /// - Output: bytes appended to the wave buffer.
        /// - What: encode fixed-width fields in little-endian order.
        /// - Dependencies: Data, withUnsafeBytes.
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36 + 2 * length))
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(rate))
        append(UInt32(rate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(UInt32(2 * length))
        for sample in samples { append(Int16(clamping: Int(sample * 32767))) }
        return data
    }
}

extension ChatSound {
    @MainActor private static var players: [ChatSound: NSSound] = [:]

    /// - Input: chat event.
    /// - Output: a quiet notification without changing system volume.
    /// - What: keep each sound alive and restart only the same cue.
    /// - Dependencies: NSSound, DispatchQueue.main.
    package func play() {
        DispatchQueue.main.async {
            guard let player = Self.players[self] ?? NSSound(data: wave()) else { return }
            Self.players[self] = player
            if player.isPlaying { player.stop() }
            let started = player.play()
            #if DEBUG
            if ProcessInfo.processInfo.environment["MYCODER_QA_CHAT_SOUNDS"] == "1" {
                NSLog("ChatSound %@ started=%d", rawValue, started ? 1 : 0)
            }
            #endif
        }
    }
}

/// Мягкий восходящий сигнал «вопрошания» для интерактивных вопросов
/// (`ask_user`). Анти-спам: минимум 2 секунды
/// между проигрываниями.
package enum QuestionSoundPlayer {
    private static let lastPlayedAt = Mutex<[String: Date]>([:])

    /// Проиграть звук (если прошло достаточно времени с прошлого раза).
    ///
    /// Вход: текущее время и проигрыватель звука (инъекция — тесты не должны
    /// издавать звуки). Выход: `true`, если звук действительно проигран.
    /// Зависимости: по умолчанию `NSSound`.
    @discardableResult
    /// - Input: `now` — Date, `playSound` — (String) -> Void
    /// - Output: Bool
    /// - What: Проиграть звук (если прошло достаточно времени с прошлого раза).
    /// - Dependencies: `ChatSound`
    package static func play(
        sessionID: String = "", now: Date = Date(),
        playSound: (String) -> Void = { name in ChatSound(rawValue: name)?.play() }
    ) -> Bool {
        let ready = lastPlayedAt.withLock { times in
            times = times.filter { now.timeIntervalSince($0.value) < 2 }
            guard times[sessionID] == nil else { return false }
            times[sessionID] = now
            return true
        }
        guard ready else { return false }
        playSound(ChatSound.question.rawValue)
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
        lastPlayedAt.withLock { $0.removeAll() }
    }
}
