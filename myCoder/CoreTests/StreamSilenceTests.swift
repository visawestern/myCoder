import Testing
import Foundation
@testable import MyCoderCore

@Suite("Часы тишины стрима (книга, п. 1.3)")
struct StreamSilenceTests {

    @Test("Статус появляется после 60 секунд и растёт")
    func statusAfterAMinute() {
        let base = Date(timeIntervalSince1970: 1_000)
        let quiet = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(59), silenceMinutes: 10)
        #expect(quiet.statusText == nil)
        let minute = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(61), silenceMinutes: 10)
        #expect(minute.statusText?.contains("1:01") == true)
        let later = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(135), silenceMinutes: 10)
        #expect(later.statusText?.contains("2:15") == true)
        #expect(!later.promptsReconnect)
    }

    @Test("Карточка после N минут тишины (по умолчанию 10)")
    func cardAfterConfiguredMinutes() {
        let base = Date(timeIntervalSince1970: 1_000)
        let nine = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(9 * 60), silenceMinutes: 10)
        #expect(!nine.promptsReconnect)
        let ten = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(10 * 60), silenceMinutes: 10)
        #expect(ten.promptsReconnect)
        let short = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(2 * 60), silenceMinutes: 2)
        #expect(short.promptsReconnect)
        // Порог ограничен разумными рамками.
        let clampedLow = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(30), silenceMinutes: 0)
        #expect(clampedLow.silenceMinutes == StreamSilenceLogic.minimumReconnectMinutes)
        let clampedHigh = StreamSilenceLogic.snapshot(lastByte: base, now: base.addingTimeInterval(30), silenceMinutes: 999)
        #expect(clampedHigh.silenceMinutes == StreamSilenceLogic.maximumReconnectMinutes)
    }

    @Test("Keep-alive-комментарий SSE считается признаком жизни")
    func keepAliveLines() {
        #expect(StreamSilenceLogic.isKeepAlive(line: ": ping"))
        #expect(StreamSilenceLogic.isKeepAlive(line: "  : keep-alive"))
        #expect(!StreamSilenceLogic.isKeepAlive(line: "data: {\"choices\":[]}"))
        #expect(!StreamSilenceLogic.isKeepAlive(line: ""))
    }

    @Test("Формат длительности")
    func elapsedFormat() {
        #expect(StreamSilenceLogic.formatElapsed(0) == "0:00")
        #expect(StreamSilenceLogic.formatElapsed(135) == "2:15")
        #expect(StreamSilenceLogic.formatElapsed(3725) == "1:02:05")
        #expect(StreamSilenceLogic.formatElapsed(-5) == "0:00")
    }

    @Test("Причина завершения стрима названа явно")
    func endReasons() {
        #expect(StreamSilenceLogic.endReason(done: true, finishReason: nil, cancelled: false) == "EOF after [DONE]")
        #expect(StreamSilenceLogic.endReason(done: false, finishReason: "length", cancelled: false) == "EOF after finish_reason=length")
        #expect(StreamSilenceLogic.endReason(done: false, finishReason: nil, cancelled: false).contains("without [DONE]"))
        #expect(StreamSilenceLogic.endReason(done: false, finishReason: nil, cancelled: true) == "cancelled by user")
    }

    @Test("Сигнал переподключения сбрасывается после одного чтения")
    func reconnectSignalConsumesOnce() {
        let signal = StreamReconnectSignal()
        #expect(!signal.consume())
        signal.request()
        #expect(signal.consume())
        #expect(!signal.consume())
    }
}
