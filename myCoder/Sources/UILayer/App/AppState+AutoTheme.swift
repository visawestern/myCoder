import Foundation
import SwiftUI

/// Automatic day/night theme (owner directive 2026-12-07): the «Auto» menu
/// item applies Sci-Fi Light from 10:00 to 18:00 and Dark at all other
/// times. The app re-checks every minute and switches by itself; picking a
/// concrete theme in the menu returns to manual mode.
extension AppState {

    /// Pick a concrete theme manually.
    ///
    /// - Input: theme chosen in the settings menu.
    /// - Output: manual mode with that theme applied.
    /// - What: switches the mode off automatic first (stopping the timer),
    ///   then applies the theme through the normal persistence path.
    /// - Dependencies: `appThemeMode`, `appTheme`.
    package func selectAppTheme(_ theme: AppTheme) {
        appThemeMode = .manual
        appTheme = theme
    }

    /// Switch to the automatic day/night theme.
    ///
    /// - Input: none.
    /// - Output: automatic mode, correct theme applied immediately.
    /// - What: the mode observer persists the mode and refreshes the timer;
    ///   the explicit apply/start keeps behaviour identical when the mode
    ///   was already automatic.
    /// - Dependencies: `applyAutoTheme`, `startAutoThemeTimer`.
    package func selectAutomaticTheme() {
        appThemeMode = .automatic
        applyAutoTheme()
        startAutoThemeTimer()
    }

    /// Apply the automatic theme for the current moment.
    ///
    /// - Input: optional date (defaults to now) for tests/startup parity.
    /// - Output: `appTheme` equals `AutoThemeLogic`'s choice.
    /// - What: assigns only on change, so a minute tick that crosses no
    ///   boundary never clears the markdown caches. If the palette is stale
    ///   (launch-time assignment bypasses `didSet`), it is repaired here.
    /// - Dependencies: `AutoThemeLogic`, `Color.mimo`.
    package func applyAutoTheme(at date: Date = Date()) {
        let target = AutoThemeLogic.theme(at: date)
        if target != appTheme {
            appTheme = target
        } else if Color.mimo.appThemeNow != target {
            // didSet не срабатывает при присваивании во время init: тема
            // в AppState уже целевая, а палитра — вчерашняя. Чиним её.
            Color.mimo.setTheme(target)
        }
    }

    /// Start (or restart) the one-minute auto-theme timer.
    ///
    /// - Input: none.
    /// - Output: exactly one running timer task while automatic.
    /// - What: cancels any previous task first; the loop sleeps 60 seconds
    ///   per tick and re-applies the day/night choice, so the 10:00 and
    ///   18:00 boundaries switch without any user action.
    /// - Dependencies: `applyAutoTheme`.
    /// Applies the automatic theme at launch (skipped under tests) and starts
    /// the one-minute timer. Extracted from `AppState.init` for the module
    /// size budget.
    package func startAutomaticThemeIfNeeded(isRunningTests: Bool) {
        guard !isRunningTests, appThemeMode == .automatic else { return }
        applyAutoTheme()
        // Присваивание в init не вызывает didSet: палитру синхронизируем явно.
        Color.mimo.setTheme(appTheme)
        startAutoThemeTimer()
    }

    /// - Input: none
    /// - Output: none
    /// - What: keeps exactly one timer task while automatic
    /// - Dependencies: autoThemeTask, applyAutoTheme
    package func startAutoThemeTimer() {
        autoThemeTask?.cancel()
        autoThemeTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard let self, !Task.isCancelled else { break }
                self.applyAutoTheme()
            }
        }
    }

    /// Stop the one-minute auto-theme timer.
    ///
    /// - Input: none.
    /// - Output: no running timer task.
    /// - What: cancels and drops the current task; safe to call twice.
    /// - Dependencies: none.
    package func stopAutoThemeTimer() {
        autoThemeTask?.cancel()
        autoThemeTask = nil
    }

    /// Sync the timer with the current mode.
    ///
    /// - Input: none (reads `appThemeMode`).
    /// - Output: timer running in automatic mode, stopped otherwise.
    /// - What: called from the `appThemeMode` observer; automatic also
    ///   applies the day/night theme immediately.
    /// - Dependencies: `applyAutoTheme`, `startAutoThemeTimer`,
    ///   `stopAutoThemeTimer`.
    package func refreshAutoThemeTimer() {
        if appThemeMode == .automatic {
            applyAutoTheme()
            startAutoThemeTimer()
        } else {
            stopAutoThemeTimer()
        }
    }
}
