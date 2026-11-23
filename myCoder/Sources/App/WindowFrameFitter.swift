import AppKit
import CoreGraphics

/// Одноразовый приём: как только у приложения появляется первый key-окно,
/// клампим его frame к видимой области экрана.
///
/// Зачем: SwiftUI/AppKit восстанавливает сохранённый frame как есть. Окно,
/// сохранённое шире экрана (живой прогон 2026-11-21 — intrinsic-ширина
/// композера с длинным gguf-id раздувала окно), macOS центрирует, и оба
/// сайдбара вместе с блоком «Цель» обрезаются за краями дисплея. Правка чистая
/// (`WindowFrameFitLogic`), этот класс только применяет её к `NSWindow`.
///
/// Правила:
/// - срабатывает ровно один раз за пуск приложения;
/// - листы, панели и прочие неосновные окна не трогаем — не тратим шанс;
/// - если сохранённый frame уже влезает, окно не двигаем вообще.
@MainActor
final class WindowFrameFitter {
    private var didFit = false
    private var observer: NSObjectProtocol?

    /// Начинает наблюдать за key-окнами. Идемпотентно.
    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let window = note.object as? NSWindow else { return }
            guard MainActor.assumeIsolated({ window.isEligibleForFit }) else { return }
            Task { @MainActor [weak self] in
                self?.fit(window)
            }
        }
    }

    /// Снимает наблюдателя. Вызывается на выходе и после успешной подгонки.
    func stop() {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
        observer = nil
    }

    /// Применяет `WindowFrameFitLogic.fit` к окну.
    func fit(_ window: NSWindow) {
        guard !didFit else { return }
        guard let screen = window.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        guard WindowFrameFitLogic.needsFit(window.frame, visible: visible) else {
            finish()
            return
        }
        let fitted = WindowFrameFitLogic.fit(window.frame, visible: visible)
        window.setFrame(fitted, display: true)
        finish()
    }

    /// Тратить одно срабатывание только на основное окно контента: листы,
    /// всплывающие меню и панели не должны съедать шанс.
    private func finish() {
        didFit = true
        stop()
    }
}

extension NSWindow {
    /// Основное окно контента, к которому имеет смысл применять подгонку.
    var isEligibleForFit: Bool {
        guard sheetParent == nil else { return false }
        guard level == .normal else { return false }
        guard styleMask.contains(.titled) else { return false }
        guard !isMiniaturized else { return false }
        return frame.width > 0 && frame.height > 0
    }
}