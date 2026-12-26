import Combine
import Foundation
import Observation

import MyCoderCore

/// Settings shared by ordinary windows in the same defaults domain.
/// A chat's override belongs to its own SessionRecordsState record, never here.
@MainActor
@Observable
package final class AppPreferencesState {
    let languageChanges = PassthroughSubject<Void, Never>()
    var values: AppSettings
    private var contextPreferenceRevision = 0
    @ObservationIgnored private var contextNotificationPending = false

    /// - Input: saved preferences in this window's defaults domain.
    /// - Output: scoped preferences.
    /// - What: preserves the existing AppSettings decoding and storage keys.
    /// - Dependencies: AppSettings.load.
    package init(defaults: UserDefaults) {
        values = AppSettings.load(from: defaults)
    }

    /// - Input: defaults for the window.
    /// - Output: saved mode, including the legacy fallback.
    /// - What: reads the shared persisted default without keeping a second mutable copy.
    /// - Dependencies: ContextModeLogic.migrated.
    func inheritedContextMode(defaults: UserDefaults) -> ContextMode {
        _ = contextPreferenceRevision
        return ContextModeLogic.migrated(
            stored: defaults.string(forKey: ContextMode.storageKey),
            legacyPointContext: defaults.object(forKey: "com.mycoder.pointContextEnabled") as? Bool ?? true)
    }

    /// - Input: this window's defaults domain at startup.
    /// - Output: canonical key persisted before any session is selected.
    /// - What: preserves the old wrapped property's startup normalization of legacy or invalid values.
    /// - Dependencies: inheritedContextMode, ContextMode.storageKey.
    func migrateInheritedContextMode(defaults: UserDefaults) {
        let mode = inheritedContextMode(defaults: defaults)
        defaults.set(mode.rawValue, forKey: ContextMode.storageKey)
    }

    /// - Input: selected mode, defaults, and the matching chat update (if any).
    /// - Output: updated preference and scoped Observation signal.
    /// - What: commits the fallback before a chat publishes; an inner edit may then supersede it.
    /// - Dependencies: ContextMode.storageKey.
    func rememberContextMode(_ mode: ContextMode, defaults: UserDefaults, publishChat: () -> Void) {
        defaults.set(mode.rawValue, forKey: ContextMode.storageKey)
        publishChat()
        guard !contextNotificationPending else { return }
        contextNotificationPending = true
        // An inherited-context reader can observe both the selected row and
        // this fallback. Signal it outside the row's synchronous delivery.
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.contextNotificationPending = false
            self.contextPreferenceRevision &+= 1
        }
    }
}
