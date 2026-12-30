import Foundation
import MyCoderCore

/// Exactly the owning app's provider/preferences domain, not a process-global
/// lookup. Foundation UserDefaults is thread-safe; the immutable wrapper and
/// Sendable credential/diagnostic callbacks are shared with role transport actors.
package struct RoleRequestDomain: @unchecked Sendable {
    private let defaultsLock = NSLock()
    private let boundDefaults: UserDefaults
    // Retain the same thread-safe Foundation object; only the reference access is locked.
    var defaults: UserDefaults { defaultsLock.withLock { boundDefaults } }
    let credentialLookup: @Sendable (CustomProvider) -> String?
    let diagnostics: StreamDiagnostics.Sink

    package init(defaults: UserDefaults, credentialLookup: @escaping @Sendable (CustomProvider) -> String?,
                 diagnostics: StreamDiagnostics.Sink = .live) {
        self.boundDefaults = defaults
        self.credentialLookup = credentialLookup
        self.diagnostics = diagnostics
    }
}
