import AppKit
import CoreGraphics

/// Как только окно становится key (и при смене экранов), клампим его
/// frame к видимой области экрана.
///
/// Зачем: SwiftUI/AppKit восстанавливает сохранённый frame как есть. Окно,
/// сохранённое шире экрана (живой прогон 2026-11-21 — intrinsic-ширина
/// композера с длинным gguf-id раздувала окно), macOS центрирует, и оба
/// сайдбара вместе с блоком «Цель» обрезаются за краями дисплея. Правка чистая
/// (`WindowFrameFitLogic`), этот класс только применяет её к `NSWindow`.
///
/// Правила:
/// - срабатывает при каждом key-окне и при смене параметров экранов:
///   окно может разрастись/уехать за край уже после запуска (смена
///   монитора, зум, восстановленный frame с другого дисплея);
/// - листы, панели и прочие неосновные окна не трогаем;
/// - окно, целиком влезающее хотя бы на один экран или растянутое на
///   несколько экранов, не двигаем вообще.
@MainActor
package final class WindowFrameFitter {
    package init() {}
    private var keyObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?

    /// Начинает наблюдать за key-окнами и сменой экранов. Идемпотентно.
    /// - Input: нет
    /// - Output: нет
    /// - What: Начинает наблюдать за key-окнами и сменой экранов. Идемпотентно.
    /// - Dependencies: `NotificationCenter.default`, `NSWindow.didBecomeKeyNotification`, `NSWindow`, `NSApplication.didChangeScreenParametersNotification`
    package func start() {
        guard keyObserver == nil else { return }
        keyObserver = NotificationCenter.default.addObserver(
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
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fitAllWindows()
            }
        }
    }

    /// Снимает наблюдателей. Вызывается на выходе.
    /// - Input: нет
    /// - Output: нет
    /// - What: Снимает наблюдателей. Вызывается на выходе.
    /// - Dependencies: `NotificationCenter.default`
    package func stop() {
        if let keyObserver {
            NotificationCenter.default.removeObserver(keyObserver)
        }
        keyObserver = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        screenObserver = nil
    }

    /// Применяет `WindowFrameFitLogic.fittedFrame` ко всем подходящим окнам.
    ///
    /// - Input: нет (окна и экраны берутся из NSApp/NSScreen).
    /// - Output: нет — окна прижимаются к видимым областям при необходимости.
    /// - What: после смены экранов ни одно окно не остаётся шире/вне дисплея.
    /// - Dependencies: `WindowFrameFitLogic.fittedFrame`.
    private func fitAllWindows() {
        for window in NSApp.windows where window.isEligibleForFit {
            fit(window)
        }
    }

    /// Применяет `WindowFrameFitLogic.fittedFrame` к окну по всем экранам.
    /// - Input: `window` — NSWindow
    /// - Output: нет
    /// - What: Применяет `WindowFrameFitLogic.fittedFrame` к окну по всем экранам.
    /// - Dependencies: `NSWindow`, `NSScreen.screens`, `WindowFrameFitLogic.fittedFrame`
    package func fit(_ window: NSWindow) {
        let visibles = NSScreen.screens.map(\.visibleFrame)
        let fitted = WindowFrameFitLogic.fittedFrame(window.frame, visibles: visibles)
        guard fitted != window.frame else { return }
        window.setFrame(fitted, display: true)
    }
}

extension NSWindow {
    /// Основное окно контента, к которому имеет смысл применять подгонку.
    package var isEligibleForFit: Bool {
        guard sheetParent == nil else { return false }
        guard level == .normal else { return false }
        guard styleMask.contains(.titled) else { return false }
        guard !isMiniaturized else { return false }
        return frame.width > 0 && frame.height > 0
    }
}