import Combine
import Foundation
import SwiftUI

/// The palette is process-wide, so all workspace windows share this owner.
@MainActor
package final class AppThemeController {
    // SwiftUI observes AppState, which forwards this actor-owned signal.
    // The controller itself does not need a nonisolated protocol witness.
    package let objectWillChange = ObservableObjectPublisher()
    private(set) var theme: AppTheme
    private(set) var mode: AppThemeMode
    private let defaults: UserDefaults
    private let resolveAutomaticTheme: @MainActor () -> AppTheme
    private let waitForMinute: @MainActor () async throws -> Void
    private let applyPalette: @MainActor (AppTheme) -> Void
    private var didStart = false
    private(set) var timer: Task<Void, Never>?

    private static let themeKey = "com.mycoder.theme"
    private static let modeKey = "com.mycoder.themeMode"

    init(
        defaults: UserDefaults,
        resolveAutomaticTheme: @escaping @MainActor () -> AppTheme = { AutoThemeLogic.theme(at: Date()) },
        waitForMinute: @escaping @MainActor () async throws -> Void = {
            try await Task.sleep(for: .seconds(60))
        },
        applyPalette: @escaping @MainActor (AppTheme) -> Void = {
            Color.mimo.setTheme($0)
            // Both caches contain resolved colors from the previous palette.
            MarkdownAttributedStringBuilder.clearCaches()
            CodeSyntaxHighlighter.resetHighlightCache()
        }
    ) {
        self.defaults = defaults
        self.resolveAutomaticTheme = resolveAutomaticTheme
        self.waitForMinute = waitForMinute
        self.applyPalette = applyPalette
        theme = defaults.string(forKey: Self.themeKey).flatMap(AppTheme.init(rawValue:)) ?? .dark
        mode = defaults.string(forKey: Self.modeKey).flatMap(AppThemeMode.init(rawValue:)) ?? .manual
    }

    deinit {
        timer?.cancel()
    }

    /// - Input: the loaded legacy theme and mode.
    /// - Output: one initialized palette and at most one minute task.
    /// - What: begins the process appearance lifecycle; later calls are ignored.
    /// - Dependencies: update, reconcileTimer.
    func start() {
        guard !didStart else { return }
        didStart = true
        let resolved = mode == .automatic ? resolveAutomaticTheme() : theme
        if resolved == theme {
            // Seed even if the stored mode/theme need no additional writes.
            applyPalette(theme)
        } else {
            update(theme: resolved, mode: mode)
        }
        // The primary window previously normalized the defaults on startup.
        if defaults.string(forKey: Self.themeKey) != theme.rawValue {
            defaults.set(theme.rawValue, forKey: Self.themeKey)
        }
        if defaults.string(forKey: Self.modeKey) != mode.rawValue {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
        }
        reconcileTimer()
    }

    /// - Input: the theme chosen explicitly in settings.
    /// - Output: manual mode and a synchronized process palette.
    /// - What: turns off scheduling and applies the chosen theme in one transaction.
    /// - Dependencies: update, reconcileTimer.
    func selectTheme(_ theme: AppTheme) {
        update(theme: theme, mode: .manual)
        reconcileTimer()
    }

    /// - Input: the next theme value, without changing its mode.
    /// - Output: updated process appearance when the value differs.
    /// - What: keeps the existing AppState programmatic theme setter.
    /// - Dependencies: update.
    func setTheme(_ theme: AppTheme) {
        update(theme: theme, mode: mode)
    }

    /// - Input: manual or scheduled mode.
    /// - Output: current selection and at most one automatic timer.
    /// - What: resolves Auto immediately; reselecting it cannot start another timer.
    /// - Dependencies: resolveAutomaticTheme, update, reconcileTimer.
    func setMode(_ mode: AppThemeMode) {
        update(theme: mode == .automatic ? resolveAutomaticTheme() : theme, mode: mode)
        reconcileTimer()
    }

    /// - Input: the next effective theme and mode.
    /// - Output: one UI invalidation for a changed appearance.
    /// - What: stores only changed process-level preferences and publishes a new palette when needed.
    /// - Dependencies: objectWillChange, UserDefaults, applyPalette.
    private func update(theme: AppTheme, mode: AppThemeMode) {
        let themeChanged = self.theme != theme
        let modeChanged = self.mode != mode
        guard themeChanged || modeChanged else { return }
        objectWillChange.send()
        self.theme = theme
        self.mode = mode
        if themeChanged {
            defaults.set(theme.rawValue, forKey: Self.themeKey)
            applyPalette(theme)
        }
        if modeChanged {
            defaults.set(mode.rawValue, forKey: Self.modeKey)
        }
    }

    /// - Input: the current appearance mode.
    /// - Output: no timer in manual mode, one in Auto.
    /// - What: stops stale work on switch to manual and re-evaluates after every minute in Auto.
    /// - Dependencies: Task, waitForMinute, resolveAutomaticTheme.
    private func reconcileTimer() {
        guard mode == .automatic else {
            timer?.cancel()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Task { @MainActor [weak self, waitForMinute] in
            while !Task.isCancelled {
                do {
                    try await waitForMinute()
                } catch {
                    // Production sleep throws only when this timer is cancelled.
                    return
                }
                guard !Task.isCancelled, let self, self.mode == .automatic else { return }
                self.update(theme: self.resolveAutomaticTheme(), mode: .automatic)
            }
        }
    }
}
