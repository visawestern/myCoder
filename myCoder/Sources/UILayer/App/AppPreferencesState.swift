import Foundation
import Observation

import MyCoderCore

/// Window-scoped owner for settings and the inherited context-mode preference.
/// A chat's override belongs to its own SessionRecordsState record, never here.
@MainActor
@Observable
final class AppPreferencesState {
    var values: AppSettings
    private var contextPreferenceRevision = 0

    /// - Input: saved preferences in this window's defaults domain.
    /// - Output: scoped preferences.
    /// - What: preserves the existing AppSettings decoding and storage keys.
    /// - Dependencies: AppSettings.load.
    init(defaults: UserDefaults) {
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

    /// - Input: selected mode and the defaults to write.
    /// - Output: updated preference and scoped Observation signal.
    /// - What: explicit mode choices update the global fallback; switching chats never writes.
    /// - Dependencies: ContextMode.storageKey.
    func rememberContextMode(_ mode: ContextMode, defaults: UserDefaults) {
        defaults.set(mode.rawValue, forKey: ContextMode.storageKey)
        contextPreferenceRevision &+= 1
    }
}
