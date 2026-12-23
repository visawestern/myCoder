import AppKit
import SwiftUI
import Testing
@testable import myCoder
import MyCoderTestSupport

/// Общий харнесс для рендер-тестов SwiftUI-вью.
///
/// Входы: экземпляр вью, реальный `AppState` (создаётся в тестовом режиме —
/// временный home, без сети), размер, цветовые схемы и время прокрутки
/// run loop.
/// Выход: `NSHostingView` реально раскладывает дерево вью, поэтому исполняются
/// `body`-цепочки и builder-замыкания. При `pump > 0` вью помещается в
/// невидимое окно и SwiftUI успевает исполнить `.onAppear`/`.task`.
/// Зависимости: AppKit + SwiftUI; никаких заглушек production-кода.
@MainActor
enum ViewSmokeHarness {

    /// Свежий AppState в изолированном UserDefaults-домене.
    static func makeState(_ label: String = "view-smoke") -> AppState {
        AppState(defaults: TestDefaults(label))
    }

    /// Рендер вью в двух цветовых схемах и двух размерах, чтобы исполнить
    /// ветки, зависящие от темы и доступной ширины.
    static func render<V: View>(
        _ view: V,
        state: AppState,
        sizes: [CGSize] = [CGSize(width: 1200, height: 800),
                           CGSize(width: 420, height: 320)],
        schemes: [ColorScheme] = [.dark, .light],
        pump: TimeInterval = 0
    ) {
        let wired = view.environmentObject(state)
            .environment(state.environment)
            .environment(state.uiServices)
            .defaultAppStorage(state.defaults)
        renderView(wired, sizes: sizes,
                   schemes: schemes, pump: pump)
    }

    /// Рендер без EnvironmentObject — для вью, которым не нужен AppState.
    static func renderStandalone<V: View>(
        _ view: V,
        sizes: [CGSize] = [CGSize(width: 800, height: 600),
                           CGSize(width: 360, height: 260)],
        schemes: [ColorScheme] = [.dark, .light],
        pump: TimeInterval = 0
    ) {
        renderView(view, sizes: sizes, schemes: schemes, pump: pump)
    }

    private static func renderView<V: View>(
        _ view: V,
        sizes: [CGSize],
        schemes: [ColorScheme],
        pump: TimeInterval
    ) {
        for scheme in schemes {
            for size in sizes {
                let host = NSHostingView(
                    rootView: view.environment(\.colorScheme, scheme)
                )
                host.frame = CGRect(origin: .zero, size: size)
                if pump > 0 {
                    // Жизненный цикл вью: onAppear/task исполняются только
                    // внутри окна. Окно невидимое и закрывается сразу.
                    let window = NSWindow(contentRect: host.frame,
                                          styleMask: [.borderless],
                                          backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    host.layoutSubtreeIfNeeded()
                    _ = host.fittingSize
                    _ = host.intrinsicContentSize
                    RunLoop.current.run(until: Date().addingTimeInterval(pump))
                    window.contentView = nil
                    window.close()
                } else {
                    host.layoutSubtreeIfNeeded()
                    _ = host.fittingSize
                    _ = host.intrinsicContentSize
                }
            }
        }
    }
}
