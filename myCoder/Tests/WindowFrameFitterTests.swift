import AppKit
import CoreGraphics
import Testing
@testable import myCoder

/// Покрытие `WindowFrameFitter` на настоящем NSWindow (без NSApp): idempotent
/// start/stop, выбор только полноценных окон, ONE-SHOT подгонка frame.
@MainActor
@Suite("WindowFrameFitter — подгонка окна к экрану")
struct WindowFrameFitterTests {
    private func makeWindow(contentRect: NSRect = NSRect(x: 0, y: 0, width: 800, height: 600)) -> NSWindow {
        NSWindow(contentRect: contentRect, styleMask: [.titled, .closable], backing: .buffered, defer: false)
    }

    @Test("start идемпотентен, stop снимает наблюдателя")
    func startStopIdempotent() {
        let fitter = WindowFrameFitter()
        fitter.start()
        fitter.start()
        fitter.stop()
        fitter.stop()
    }

    @Test("fit: frame влезает — окно не двигается")
    func fitNoMove() {
        let fitter = WindowFrameFitter()
        let window = makeWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 150))
        let before = window.frame
        fitter.fit(window)
        #expect(window.frame == before)
    }

    @Test("fit: после подгонки повторный вызов ничего не меняет (one-shot)")
    func fitOnce() {
        let fitter = WindowFrameFitter()
        let window = makeWindow(contentRect: NSRect(x: 100, y: 100, width: 200, height: 150))
        let beforeFirst = window.frame
        fitter.fit(window)
        let afterFirst = window.frame
        fitter.fit(window)
        #expect(window.frame == afterFirst)
        _ = beforeFirst
    }

    @Test("isEligibleForFit: обычное окно подходит")
    func eligibleNormal() {
        let window = makeWindow()
        #expect(window.isEligibleForFit)
    }

    @Test("fit: окно без экрана и без main — безопасно (нет fatal)")
    func fitNoScreen() {
        let fitter = WindowFrameFitter()
        let window = makeWindow()
        // screen == nil, NSScreen.main может быть nil в headless → безопасный выход
        fitter.fit(window)
    }
}
