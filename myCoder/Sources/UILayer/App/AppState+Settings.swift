import Foundation
import SwiftUI
import AppKit

/// Язык и обновление настроек.
extension AppState {
    package var settings: AppSettings {
        get { preferences.values }
        set {
            let previous = preferences.values
            preferences.values = newValue
            newValue.save(to: defaults)
            // The process proxy belongs to the production settings domain.
            if !Self.isRunningTests && defaults === UserDefaults.standard {
                ModelProxyRotation.shared.update(text: newValue.httpProxy)
            }
            if previous.indexRepositories != newValue.indexRepositories || previous.indexNewFolders != newValue.indexNewFolders {
                updateProjectFileIndexWatcher(for: selectedWorkspace)
            }
        }
    }

    package var appLanguage: AppLanguage {
        AppLanguage.from(stored: settings.language)
    }

    /// - Input: `mutate` — мутатор копии настроек.
    /// - Output: нет.
    /// - What: применяет мутатор к копии и записывает настройки через владельца.
    /// - Dependencies: `AppSettings`.
    package func updateSettings(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
    }

    /// - Input: `language` — новый язык.
    /// - Output: нет.
    /// - What: пишет rawValue в настройки, меняет язык рантайма и шлёт objectWillChange.
    /// - Dependencies: `updateSettings`, `LocalizationRuntime`, `AppLanguage`.
    package func setLanguage(_ language: AppLanguage) {
        updateSettings { $0.language = language.rawValue }
        LocalizationRuntime.currentLanguage = language
        // Invalidate existing environment readers in every window sharing these preferences.
        preferences.languageChanges.send()
    }
}
