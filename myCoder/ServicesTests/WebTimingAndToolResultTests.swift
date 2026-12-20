import Foundation
import Testing
@testable import MyCoderCore
@testable import MyCoderStorage
@testable import MyCoderServices

/// Чистые ветви антибан-тайминга и загрузчика результатов тулов.
@Suite("Web timing / ToolResultLoader — edge-ветви")
struct WebTimingAndToolResultTests {

    @Test("WebAntiBanTiming.delayMs: база 0/отрицательная → 0")
    func delayGuards() {
        #expect(WebAntiBanTiming.delayMs(base: 0, randomUnit: 0.5) == 0)
        #expect(WebAntiBanTiming.delayMs(base: -10, randomUnit: 0.5) == 0)
    }

    @Test("WebAntiBanTiming.delayMs: jitter в обе стороны и сэмплирование")
    func delayJitter() {
        let low = WebAntiBanTiming.delayMs(base: 100, jitterPercent: 20, randomUnit: 0)
        let high = WebAntiBanTiming.delayMs(base: 100, jitterPercent: 20, randomUnit: 0.999999)
        #expect(low == 80)
        #expect(high == 120)
        #expect(WebAntiBanTiming.typingDelayMs(base: 100, randomUnit: 0) == 50)
        #expect(WebAntiBanTiming.typingDelayMs(base: 100, randomUnit: 0.999999) == 150)
    }

    @Test("ToolResultLoader.load: пустые шаги → пустой словарь (БД не трогаем)")
    @MainActor
    func toolResultEmpty() {
        #expect(ToolResultLoader.load(for: [], store: ToolResultStore()).isEmpty)
    }
}
